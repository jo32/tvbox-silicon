import SwiftUI
import TVCore
#if os(macOS)
import ImageIO
#endif

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    /// The phone lists `rss` in More (#11196); elsewhere RSS lives on the Sources page (Sources › RSS), which the
    /// assistant's "rss" page and QA's `-qaSection rss` still lead to.
    case home = "Watch Now", discover = "Discover", live = "Live TV", music = "Music", manga = "Manga", novels = "Novels", rss = "RSS", search = "Global Search", sites = "Sources", files = "Cloud Files", favorites = "Favorites", history = "Playback History", downloads = "Downloads", settings = "Settings", more = "More"
    /// Messages from the website (App/Announcements.swift); only the phone lists it, in More.
    case messages = "Messages"
    /// The listening pages More used to list after the sections (#9218): sections, so Edit Tab Bar orders them (#10091,
    /// #10033). Only the phone lists them; elsewhere they are in Music's library.
    case podcasts = "Podcasts", audiobooks = "Audiobooks", radio = "Radio"
    /// Apple TV's sidebar item for the song playing, first while one is loaded; it opens the player.
    case nowPlaying = "Now Playing"
    /// Incognito mode (#3021): listed with the sections, as the owner asked, but a switch rather than a page. Choosing
    /// it turns `Incognito` on or off where the viewer is.
    case incognito = "Incognito"
    /// The holiday on now (App/Festivals.swift): a tab only while one lasts, in More unless Holiday Page says otherwise,
    /// and never in a saved order.
    case festival = "Holidays"
    /// Slots for the tabs the website adds (`FestivalFeed.WebTab`, App/ActivityPage.swift), named and drawn as the feed
    /// says; never in a saved order either.
    case activity1 = "Activity 1", activity2 = "Activity 2", activity3 = "Activity 3"
    var id: String { rawValue }
    /// Pages the app can open on: places one browses from, not Search, Settings or a folded tab (#1673). Holidays
    /// is there too (#9639): chosen, it opens only while a holiday's page is in the tabs (`Store.openingSection`).
    static let launchChoices: [AppSection] = [.home, .discover, .live, .music, .manga, .novels, .sites, .files, .favorites, .downloads, .festival]
    /// The raw values are also saved settings and QA arguments, so the offline cache keeps its old one.
    var title: String {
        if let activity { return activity.title.text() }
        return self == .downloads ? L10n.text("Offline Cache") : L10n.text(rawValue)
    }
    /// Where Software Update lives: Settings, or More when Settings is folded into it.
    var showsUpdateBadge: Bool { self == .settings || self == .more }
    var icon: String {
        switch self {
        case .home: "play.rectangle.fill"
        case .discover: "safari.fill"
        case .search: "magnifyingglass"
        case .live: "antenna.radiowaves.left.and.right"
        case .music: "music.note"
        case .podcasts: "dot.radiowaves.left.and.right"
        case .audiobooks: "headphones"
        case .radio: "antenna.radiowaves.left.and.right"
        case .manga: "book.fill"
        case .novels: "text.book.closed.fill"
        case .rss: "dot.radiowaves.up.forward"
        case .sites: "square.grid.2x2.fill"
        case .files: "folder.fill"
        case .favorites: "heart.fill"
        case .downloads: "arrow.down.circle.fill"
        case .history: "clock.arrow.circlepath"
        case .settings: "slider.horizontal.3"
        case .messages: "megaphone.fill"
        case .more: "ellipsis"
        case .nowPlaying: "waveform"
        case .incognito: "eye.slash.fill"
        case .festival: "gift.fill"
        case .activity1, .activity2, .activity3: activityLook.symbol
        }
    }
}

#if os(tvOS)
enum TVBack {
    /// Settings › Back Stays in the App: Back on the sidebar never leaves the app.
    static let staysInAppKey = "tv.backStaysInApp"
    /// Settings › Press Back Twice to Stop: in the player, the first Back only says a second one stops (#1907, #2456).
    static let twiceToStopKey = "tv.backTwiceToStop"
    /// How long the first Back waits for the second.
    static let twiceWindow = 2.5
}
#endif

/// The app-wide error alert.
private struct StoreErrorAlert: ViewModifier {
    @Environment(Store.self) private var store
    #if os(macOS)
    /// The main window used last. Every window shares the store, so each showed the alert, and closed ones, whose views
    /// the Mac keeps, came back with it (#8606).
    @MainActor @Observable final class LastActive {
        static let shared = LastActive()
        var window: UUID?
    }
    @Environment(\.appearsActive) private var active
    @State private var id = UUID()
    private var presents: Bool { LastActive.shared.window == id }
    #else
    private var presents: Bool { true }
    #endif

    func body(content: Content) -> some View {
        content
            .alert(L10n.text("Unable to Complete"), isPresented: Binding(get: { presents && store.error != nil }, set: { if !$0, presents { store.error = nil } })) {
                Button(L10n.text("OK"), role: .cancel) { store.error = nil }
            } message: { Text(store.error ?? "") }
            #if os(macOS)
            .onChange(of: active, initial: true) { _, active in
                if active || LastActive.shared.window == nil { LastActive.shared.window = id }
            }
            #endif
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Updates.self) private var updates
    @Environment(Announcements.self) private var announcements
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    /// Navigation paths live here rather than in each tab's `@State`: `TabView` rebuilds its pages (iOS 17's
    /// `.id(tabs)`, and a tab whose identity changes), which dropped the stack and sent the viewer back to the
    /// first page after playing a video and switching tabs. On Mac each library window has its own RootView.
    @State private var sectionPaths = SectionPaths()
    /// The More tab's stack, untyped so it can hold both More sections and `Route` pages, with one stable
    /// `openRoute` for its life (#272).
    private var moreStack: RoutePath { sectionPaths.path(for: .more) }
    @State private var moreSection: AppSection = .settings
    /// Whether the More tab's stack has been on screen, and so stays loaded while another tab shows (#7194).
    @State private var moreShown = false
    #if os(iOS)
    /// The tab a search kept in More was opened from (Search Sources on a Discover title in the Discover tab, a Watch Now
    /// card): Back that empties More's stack returns there, to the page that searched, not to the More list (#6852).
    @State private var moreReturnsTo: AppSection?
    #endif
    #if os(iOS)
    @AppStorage(PhoneTabs.storageKey) private var storedTabs = ""
    /// The icon the viewer picked for each section in Edit Tab Bar › Icons (#5525); empty when none.
    @AppStorage(TabIconChoices.key) private var storedTabIcons = ""
    /// The destination picked for a long press on each tab in Edit Tab Bar › Long Press (#9361); empty when none.
    @AppStorage(TabLongPressActions.key) private var storedTabActions = ""
    /// iPad: the viewer last left the tabs as the top bar, not the sidebar, so launch that way (#4117).
    @AppStorage(PhoneTabs.ipadTopBarKey) private var startsInTopBar = false
    /// iPad: remember the last placement or always start in the sidebar or top tab bar (#10919).
    @AppStorage(IPadSidebarPlacement.key) private var sidebarPlacementRaw = IPadSidebarPlacement.standard.rawValue
    @State private var appliedLaunchPlacement = false
    /// iPad: what the viewer changed in the top bar with iPadOS's own customization (`IPadTopBar`, #4116).
    @AppStorage(IPadTopBar.storageKey) private var storedTopBar = ""
    /// The window's width, for how many tabs the iPad's top bar has room for.
    @State private var tabsWidth: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    /// The size classes the tab set is built for, a moment behind the window's: see `followsSizeClasses`.
    @State private var tabSizeClasses: TabSizeClasses?
    /// Now Playing zooms out of the mini player on an iPhone (`musicNowPlaying`).
    @Namespace private var nowPlayingZoom
    #endif
    /// Where covers and the pages that grow out of them find each other (`CoverZoom`).
    @Namespace private var covers
    /// The language the pages are built in, watched so a new one builds them again (#9171). Text is read in the language
    /// wanted when a page is built (`L10n`); this only says when the pages must be built again.
    @State private var languageWatch = LanguageWatch.shared
    #if os(macOS)
    /// The detail column's stack is State SwiftUI owns: a Binding over a plain class doesn't invalidate
    /// the view when the path changes from outside, which left the old page on screen after a swipe
    /// until a section switch (#1132). `sectionPaths` archives each section's path when the viewer leaves.
    @State private var detailPath = NavigationPath()
    /// One page back in the section on screen, for `MacSwipeBack`.
    private func swipeBack() {
        guard !detailPath.isEmpty else { return }
        detailPath.removeLast()
    }
    @State private var nowPlayingShown = false
    @State private var musicWindow: ObjectIdentifier?
    private var showsNowPlaying: Bool {
        store.music.track != nil && store.music.windows.showsPlayer(in: musicWindow)
    }
    @State private var hidesToolbar = false
    /// The stack is changing because the section did.
    @State private var changesSection = false
    #if os(macOS)
    @State private var columns: NavigationSplitViewVisibility = .all
    // Read once for this window. Writing the preference during a drag must not change the split view's ideal width
    // and fight its own layout; AppKit keeps the live width for this window.
    @State private var sidebarIdealWidth = MacSidebarWidthPreference.savedWidth()
    /// What the viewer had before the reader folded the sidebar away.
    @State private var columnsBefore: NavigationSplitViewVisibility = .all
    #endif
    #endif
    private var tabs: [AppSection] {
        #if os(iOS)
        if phoneTabs { return phoneArrangement.bar + [.more] }
        #endif
        #if os(tvOS)
        if !tvMore.isEmpty { return Array(sections.prefix(Self.topBarSlots - 1)) + [.more] }
        #endif
        return sections
    }
    private var sections: [AppSection] {
        #if os(iOS)
        // The iPad's sidebar, in the order set in Settings > Edit Tab Bar (#427).
        return Festivals.shared.placing(PhoneTabs.sidebar(stored: storedTabs, hiding: store.hiddenSections))
        #else
        #if os(tvOS)
        // In the order set in Settings › Sidebar, without the sections switched off there (#5975).
        let sections = Festivals.shared.placing(store.sidebarLayout.shown(hiding: store.hiddenSections))
        #else
        let sections = Festivals.shared.placing([AppSection.home, .discover, .live, .music, .manga, .novels, .search, .sites, .files, .history, .favorites, .downloads, .incognito, .settings]
            .filter { !store.hiddenSections.contains($0) })
        #endif
        #if os(tvOS)
        // Where the remote already goes to change section, so the song is one move away from anywhere.
        // Only in the sidebar (tvOS 26; tvOS 27 uses the sidebar header): on tvOS 17 and 18's classic top tab
        // bar, prepending a tab when a song starts shifts every tab right by one slot and leaves the Music tab
        // blank and blurred with nothing focusable inside it (#2583). Music's own pages keep a Now Playing button.
        if #available(tvOS 26, *), store.music.track != nil, !MusicSidebarNowPlaying.inSidebarHeader { return [.nowPlaying] + sections }
        #endif
        return sections
        #endif
    }
    #if os(tvOS)
    /// tvOS 17 and 18 have the tab bar along the top (see `tabView`), and selecting its eighth or a later tab does
    /// nothing. Past its seventh place, the bar ends in More with the rest, as on iPhone.
    private static let topBarSlots = 7
    private var tvMore: [AppSection] {
        if #available(tvOS 26, *) { return [] }
        return sections.count > Self.topBarSlots ? Array(sections.dropFirst(Self.topBarSlots - 1)) : []
    }
    #endif
    /// A message from the website waits while a video plays or another alert or sheet is up.
    private var messageWaits: Bool {
        var busy = store.playing != nil || store.error != nil || updates.sheet != nil || updates.message != nil || PluginSignIn.shared.prompt != nil
            || DriveAccessPrompt.shared.request != nil
        #if os(tvOS)
        busy = busy || store.music.presentsPlayer
        #endif
        return busy
    }
    var body: some View {
        @Bindable var store = store
        Group {
            #if os(macOS)
            NavigationSplitView(columnVisibility: $columns) {
                // Choosing the section already shown goes back to its first page, as the iPad's tab bar and sidebar do (#3694).
                MacSidebar(reselect: {
                               guard !detailPath.isEmpty else { return false }
                               detailPath = NavigationPath()
                               return true
                           },
                           openSettingsCategory: { category in
                               // Another category is beside this one, not a page back from here.
                               changesSection = category != store.macSettingsCategory && !detailPath.isEmpty
                               detailPath = NavigationPath()
                               store.macSettingsCategory = category
                           })
                    .background { MacSidebarWidthObserver() }
                    .navigationSplitViewColumnWidth(min: MacSidebarWidthPreference.minimum, ideal: sidebarIdealWidth,
                                                    max: MacSidebarWidthPreference.maximum)
            } detail: {
                // The music bar floats over every page while a song is loaded, as in Music.
                // The stack stays put across sections. Rebuilding it resets the sidebar column, so a
                // section change collapsed the sidebar while the new page was still a placeholder.
                NavigationStack(path: $detailPath) { content(store.section).musicBar().macPage().routeDestinations() }
                    .macCrossfade("\(store.section.rawValue) \(store.section == .settings ? String(describing: store.macSettingsCategory) : "")", column: true)
                    .environment(\.openRoute, RouteOpener { detailPath.append($0) })
                    .environment(\.swapRoute, RouteOpener { if !detailPath.isEmpty { detailPath.removeLast() }; detailPath.append($0) })
                    // A page the assistant opened, for the section on screen.
                    .agentPages(accepts: { $0 == store.section }) { detailPath.append($0) }
                    .overlay {
                        if store.section != .festival || !detailPath.isEmpty { ThemedTitleBand() }
                    }
                    // A two-finger swipe right goes back a page, as in Safari (#1132): the stack has no
                    // such gesture of its own on the Mac. Not while a video or Now Playing is up, where
                    // a sideways swipe scrubs instead.
                    .background {
                        MacSwipeBack(isEnabled: { !detailPath.isEmpty && store.playing == nil
                                                    && !showsNowPlaying },
                                     goBack: swipeBack)
                    }
            }
            // The assistant's inspector belongs to the window, beside every page: on the detail stack it was only
            // drawn beside the root page, and with it open the stack stopped showing pages pushed past the second.
            .assistantHost()
            .onChange(of: detailPath.count) { before, now in
                // One page back: its cover goes back too. A section's own stack coming in is not that.
                MacPages.goesBack = now == before - 1 && !changesSection
                MacPages.way = changesSection ? .across : now > before ? .deeper : .back
                changesSection = false
            }
            .onChange(of: store.section) { oldSection, newSection in
                changesSection = detailPath.count != sectionPaths.path(for: newSection).path.count
                // Each section keeps its own stack: archive the one on screen and restore the new one.
                sectionPaths.path(for: oldSection).path = detailPath
                detailPath = sectionPaths.path(for: newSection).path
                // Editing ends first. Send Feedback puts the cursor in its message, and on macOS 15 its page stayed over the
                // section picked in the sidebar, which showed only after Back (#3692; macOS 26 pops it either way).
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            .onChange(of: store.hidesSidebar) { _, hide in
                if hide { columnsBefore = columns }
                // At once, under the fade below. Animated, the split view laid the reader and the page it came from out again at
                // every width on the way, on the main thread, just as the book opens.
                var change = Transaction()
                change.disablesAnimations = true
                withTransaction(change) { columns = hide ? .detailOnly : columnsBefore }
            }
            .macCrossfade(store.hidesSidebar)
            .overlay {
                if nowPlayingShown { MusicMacNowPlaying().ignoresSafeArea().macPage(from: store.music.windows.cover, fades: false) }
            }
            // Now Playing fades in over the window while the bar's cover grows into its place.
            .macCrossfade(nowPlayingShown)
            .overlay { WatchLobbyOverlay() }
            .overlay { MacFlightLayer().ignoresSafeArea() }
            .background { NowPlayingWindowChrome(active: hidesToolbar || store.watchLobbyPresented, store: store) }
            .background { MusicMiniPlayerTrigger(windowID: $musicWindow) }
            .onChange(of: showsNowPlaying, initial: true) { before, show in
                // The song and panel outlive the window (#10792). On reopening there is no bar to
                // animate from, and the first click must act on the panel the listener actually sees.
                if before == show {
                    nowPlayingShown = show
                    hidesToolbar = show
                    return
                }
                // Hiding the toolbar moves the page under it. The player covers the window first and
                // the toolbar goes then; closing brings the toolbar back before the player goes.
                if show {
                    store.music.windows.cover?.prepare(UUID())
                    nowPlayingShown = true
                    Task {
                        try? await Task.sleep(for: .seconds(MacMotion.flight))
                        if nowPlayingShown { hidesToolbar = true }
                    }
                } else {
                    hidesToolbar = false
                    MacPages.goesBack = true
                    nowPlayingShown = false
                }
            }
            #else
            // The system tab bar on every size class: iOS 26 floats it over content and
            // collapses extra sections into More, which a hand-built bar imitated poorly.
            platformTabs.assistantHost()
            #endif
        }
        // A new language builds every page again, so each says its words in it (#9171): text is read when a page is
        // built (`L10n` reads the language wanted then), and a page already drawn has no reason to draw itself again.
        //
        // Here, and not on `TVBoxApp` around `RootView`: that would start the tasks the app runs once all over again
        // (the subscriptions restored, the update check, Watch Now's preload). Rebuilt inside `RootView`, those keep
        // running, and so does this view's own state — the sections' stacks above all, which put the viewer back on the
        // page they were on, the settings page they chose the language on included, drawn again in the new language.
        .id(languageWatch.language)
        #if os(macOS)
        .background {
            MacWindowCloseObserver(navigation: store.windowNavigation) { [sectionPaths, section = store.section, detailPath] in
                sectionPaths.snapshot(showing: section, detailPath: detailPath)
            }
        }
        .onAppear {
            guard let paths = store.windowNavigation.take() else { return }
            detailPath = sectionPaths.restore(paths, showing: store.section)
        }
        #endif
        .onChange(of: store.section) { previous, section in
            // Leaving Global Search for another tab ends the search instead of pausing it to carry on later (#10614):
            // what came in stays, and Continue search asks the rest if the viewer wants it. But a search with no tab
            // of its own is hosted as it opens: in More (`openInMore` makes the section `.more`), or over the page
            // it came from (`opensOverPage`). That bounce is the search arriving, not the viewer leaving it, and
            // ending it there left the page it had just opened on "Search paused" with no results and only
            // Continue search to start it again — `leave()` clears `suspended`, so the page's own
            // `resumeSuspended` on appearing did nothing. Leaving the tab that hosts it still ends it below.
            #if os(macOS)
            // The Mac shows the section itself; there is no hosting bounce to spare.
            let hosting = false
            #else
            let hosting = previous == .search && (section == .more && moreSection == .search || opensOverPage(.search))
            #endif
            if section != .search && !hosting { store.searchModel.leave() }
        }
        // The holiday ended, or Holiday Page moved it out of the tabs, while its tab was open.
        .onChange(of: Festivals.shared.tab) { _, tab in
            if tab == nil && store.section == .festival { store.section = .home }
        }
        // The same for a tab the website added.
        .onChange(of: Festivals.shared.activities) {
            if AppSection.activities.contains(store.section), Festivals.shared.activity(in: store.section) == nil { store.section = .home }
        }
        // A Baidu or Aliyun line waiting for its plugin's sign-in code to be scanned.
        .sheet(item: Binding(get: { PluginSignIn.shared.prompt }, set: { if $0 == nil { PluginSignIn.shared.dismiss() } })) {
            PluginSignInView(prompt: $0)
        }
        #if os(tvOS)
        .fullScreenCover(isPresented: Binding(get: { store.music.presentsPlayer }, set: { store.music.presentsPlayer = $0 })) { MusicPlayerScreen() }
        #endif
        // A video and a song never play over each other. The song stops rather than pausing, so its strip
        // doesn't stay over the video and every page after it (#289); where it was stays saved, and
        // Music's Continue Playing picks it up.
        .onChange(of: store.playing) { _, channel in
            if let channel, !store.music.stoppedForMusicVideo(channel) { store.music.stop() }
        }
        .task {
            WatchSharePlay.shared.listen(store)
            #if DEBUG
            await WatchTogether.shared.launchForQA(store)
            #endif
        }
        #if !os(tvOS)
        .overlay(alignment: .bottomTrailing) {
            WatchTogetherPill().padding(.trailing, 16)
                #if os(macOS)
                .padding(.bottom, store.music.showsStrip(videoPlaying: store.playing != nil) ? 126 : 66)
                #else
                .padding(.bottom, store.music.track == nil ? 66 : 126)
                #endif
        }
        #endif
        .modifier(NovelListeningHost(covers: covers))
        .modifier(PlayerPresentation(playing: $store.playing))
        #if os(tvOS) || os(macOS)
        // What another device sent, while it opens.
        .overlay { PlayOnIncoming().animation(.spring(duration: 0.4), value: PlayOnController.shared.incoming?.title) }
        #endif
        #if !os(tvOS)
        .overlay { MusicCoverFlightLayer() }
        #endif
        .updatePresentation(updates, playing: store.playing != nil)
        .announcementPresentation(announcements, blocked: messageWaits)
        .modifier(StoreErrorAlert())
        // A source's first read of a drive sign-in: may its subscription use it?
        .driveAccessDialog()
        #if os(iOS)
        // Now Playing covers this on iPhone and iPad, so it asks while it is open.
        .musicPlaylistPrompts(active: !store.music.presentsPlayer).modifier(MusicPlaylistToastHost(active: !store.music.presentsPlayer, bottomPadding: 96))
        .musicInstrumentalChoices(active: !store.music.presentsPlayer)
        #elseif os(tvOS)
        .musicPlaylistPrompts().modifier(MusicPlaylistToastHost(active: !store.music.presentsPlayer))
        // Now Playing covers this on Apple TV too, and asks itself while it is open.
        .musicInstrumentalChoices(active: !store.music.presentsPlayer)
        #else
        .musicPlaylistPrompts().modifier(MusicPlaylistToastHost(active: !store.music.presentsPlayer))
        .musicInstrumentalChoices()
        #endif
    }

    #if !os(macOS)
    #if os(iOS)
    /// The phone's tab bar: the tabs the viewer arranged in Settings, then More with the rest. Which screens use
    /// it, and why: `PhoneTabs.inUse`.
    @AppStorage(PhoneTabs.labelsKey) private var showsTabLabels = true
    @AppStorage(PhoneTabs.collapsesKey) private var collapsesTabBar = true
    private var phoneTabs: Bool { PhoneTabs.inUse(horizontal: tabSizes.horizontal) }
    /// Sections a phone reaches through More, as arranged in the tab bar editor.
    private var inMore: [AppSection] { phoneArrangement.more }
    /// The bar and More as arranged in the tab bar editor, with the Holidays tab in the bar while a holiday lasts.
    private var phoneArrangement: PhoneTabs {
        Festivals.shared.placing(PhoneTabs(stored: storedTabs).arranged(slots: barSlots, hiding: store.hiddenSections), slots: barSlots)
    }
    private var barSlots: Int { PhoneTabs.slots(horizontal: tabSizes.horizontal, vertical: tabSizes.vertical) }
    private var tabSizes: TabSizeClasses { tabSizeClasses ?? TabSizeClasses(horizontal: sizeClass, vertical: verticalSizeClass) }
    struct TabSizeClasses: Equatable {
        var horizontal: UserInterfaceSizeClass?
        var vertical: UserInterfaceSizeClass?
    }

    /// The tab set changes with the size class: the iPad's sidebar sections become the phone bar and More, and
    /// iPhone Duo's bar gains or loses places. Changed in the same update as the size class, it stopped the app
    /// on iOS 27.0 and 27.1 ("-[__NSArrayM insertObject:atIndex:]: object cannot be nil" in
    /// `-[UITabBarController _tabs_rebuildTabBarItemsAnimated:]`, TestFlight 47-51): SwiftUI let go of the leaving
    /// tabs' view controllers, then UIKit rebuilt the bar for the new size class from the old tabs, and a leaving
    /// tab among its first places had no item. On an iPad with Music in the sidebar, every resize to a narrow
    /// window did it. The tab set now follows on the next turn of the main actor, so UIKit lays out the new size
    /// class with the tabs it has, then gets the new ones.
    private func followsSizeClasses(_ now: TabSizeClasses) {
        guard tabSizeClasses != nil else { tabSizeClasses = now; return }
        Task { @MainActor in tabSizeClasses = now }
    }
    #endif
    private var platformTabs: some View {
        trailedTabs
            // Incognito is a switch, not a page: choosing it in the tab bar or the sidebar turns it on or off, and the
            // viewer stays where they were, as with Now Playing on Apple TV.
            .onChange(of: store.section) { previous, section in
                guard section == .incognito else { return }
                store.section = previous == .incognito ? .home : previous
                Incognito.shared.toggle()
            }
            // A section with no tab and no place in More, switched off in Hide or Show Sections or Apple TV's Sidebar: a
            // button to it (Watch Now's Continue Watching, a search for a title) opened More's list instead (#9493). Its
            // page opens over the one the viewer is on, so Back returns there.
            .onChange(of: store.section) { previous, section in
                guard previous != section, opensOverPage(section), let under = tabs.contains(previous) ? previous : tabs.first else { return }
                store.section = under
                sectionPaths.path(for: under).opener(Route { AnyView(SectionPage(section: section).tvDefaultControls()) })
            }
            #if os(tvOS)
            .musicSidebarHeader()
            // Now Playing is not a page: choosing it opens the full-screen player over the section
            // the viewer was in. The sidebar selects on a click, not on focus, so passing it opens nothing.
            .onChange(of: store.section) { previous, section in
                guard section == .nowPlaying else { return }
                store.section = previous == .nowPlaying ? .music : previous
                store.music.presentsPlayer = true
            }
            // tvOS 17 and 18: a section in More opens there, whether a button or a newly shown section moved it in.
            .onChange(of: store.section) { _, section in openInMore(section) }
            .onChange(of: tvMore) { _, more in
                if more.isEmpty && store.section == .more { store.section = moreStack.path.isEmpty ? .home : moreSection }
                else { openInMore(store.section) }
            }
            #endif
            #if os(iOS)
            .minimizesTabBarOnScroll(collapsesTabBar)
            .background { if FloatingTabBar.inUse { FloatingTabBar(section: store.section, accent: ColorThemes.shared.current.palette) } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
            .background {
                if #available(iOS 26, *), collapsesTabBar, phoneTabs {
                    // A scroll back up brings a minimized bar back (#3923).
                    TabBarScrollUpWatcher()
                }
            }
            .background {
                if UIDevice.current.userInterfaceIdiom == .phone, phoneTabs {
                    TabShortcuts(actions: shownTabActions, tabs: tabs,
                                 sections: inMore.filter { $0 != .incognito && $0 != .nowPlaying }) { section in
                        openShortcut(section)
                    }
                }
            }
            .background {
                if phoneTabs, Festivals.shared.isNew, inMore.contains(.festival) {
                    TabBadgeSymbol(name: "gift.fill", section: store.section)
                }
            }
            .onChange(of: TabSizeClasses(horizontal: sizeClass, vertical: verticalSizeClass), initial: true) { previous, now in
                followsSizeClasses(now)
                // Unfolding iPhone Duo moves the app to the inner display; UIKit can keep the outer screen's
                // orientation there until a relaunch, with or without a player open. Ask it to re-evaluate (#3094).
                if now.horizontal == .regular && now.vertical == .regular && previous != now { PlayerOrientation.refresh() }
            }
            .environment(\.sectionsInMore, phoneTabs ? inMore : [])
            .musicAccessory(enabled: ListeningStrip.shown(store) != nil && !store.music.stripGivesWay && phoneTabs)
            // Opened from the mini player; swiping down closes it, as in Music.
            .environment(\.coverZoomSpace, covers)
            .musicNowPlaying(isPresented: Binding(get: { store.music.presentsPlayer }, set: { store.music.presentsPlayer = $0 }), zoom: nowPlayingZoom, store: store)
            // `initial`: the launch page (#1673) can be a section under More before any change happens.
            .onChange(of: store.section, initial: true) { previous, section in
                // Any other tab or section: More's Back has no other tab to return to.
                if section != .more { moreReturnsTo = nil }
                guard phoneTabs, section != .incognito, inMore.contains(section) else { return }
                if previous == .more {
                    // From a page of More's own (Search Sources on a Discover detail, say), the section
                    // joins the stack it came from, so Back returns to that page, not the More list.
                    moreSection = section
                    moreStack.path.append(section)
                } else {
                    // A search from a tab's page: opening it in More makes the section `.more`, which clears
                    // `sectionBeforeSearch`, so the tab it came from is kept here for Back (#6852).
                    let origin = section == .search ? store.sectionBeforeSearch : nil
                    openInMore(section)
                    if let origin, origin != .more, tabs.contains(origin) { moreReturnsTo = origin }
                }
            }
            // Closing iPhone Duo narrows the side bar back to four: a section that just left it opens inside More.
            .onChange(of: barSlots) { _, _ in
                if phoneTabs && inMore.contains(store.section) { openInMore(store.section) }
            }
            .onChange(of: phoneTabs) { _, phone in
                if !phone && store.section == .more { store.section = moreStack.path.isEmpty ? .settings : moreSection }
                else if phone && inMore.contains(store.section) { openInMore(store.section) }
            }
            #endif
    }

    /// Its own property: in `platformTabs` the compiler gave up on the chain.
    private var trailedTabs: some View {
        rootTabs
            // The settings-return trail (#10119, #9693; see `noteSettingsReturn`): every section change that
            // touches Settings, Watch Now or More, in the order the handlers below then correct it, plus the
            // tab set and More's section changing under them — editing the tab bar or hiding a section is
            // done in Settings, and the tab view is rebuilt for a new tab set (`.id(tabs)`).
            .onChange(of: store.section) { previous, section in noteSectionTrail(previous, section) }
            .onChange(of: tabs) { before, after in noteTabsTrail(before, after) }
            .onChange(of: moreSection) { before, after in noteMoreTrail(before, after) }
    }

    /// On Apple TV, Back on the sidebar leaves the app, which is easy to do by mistake (#499). From any other section it
    /// goes to Watch Now first, and only Back on Watch Now's sidebar leaves. With Back Stays in the App on, Back on the
    /// sidebar goes to the launch page and never leaves; the TV button still does.
    /// `onExitCommand` on the tab view hears Back only while the sidebar has focus: pages, pushed pages, sheets and the
    /// player handle their own, and Back from a page still moves to the sidebar (#404). An empty handler would keep the
    /// press too, so at the root of Watch Now there is none (`nil`) and Back leaves as usual. The modifier stays in place rather than
    /// in an `if`: swapping views would rebuild the tab view and every section's state with it when moving to or from
    /// Watch Now. tvOS 17 and 18 have UIKit's tab bar along the top instead, and Back with focus on it never reaches
    /// `onExitCommand`: it left the app from any section, even right after choosing one there (tg 37641). `TopTabBarBack`
    /// hears it there. It is installed rather than drawn: a view added around the tab view, even a background, made
    /// `onExitCommand` hear Back from the pages too, and Back from a page went to Watch Now instead of up to the bar.
    @ViewBuilder private var rootTabs: some View {
        #if os(tvOS)
        tabView.onExitCommand(perform: sidebarBack)
            .onAppear { if #unavailable(tvOS 26) { TopTabBarBack.shared.install { tabsBack } } }
        #else
        tabView
        #endif
    }
    #if os(tvOS)
    @StoredSetting(TVBack.staysInAppKey) private var backStaysInApp = false
    /// Only the exit decision needs to observe the path. Even on Watch Now, focus can move to the
    /// sidebar while a detail is still up. With no handler there, Back leaves instead of popping it.
    private var sidebarBack: (() -> Void)? { tvMore.isEmpty ? tabsBack : nil }
    /// `sidebarBack` with More in the tab bar too, for `TopTabBarBack`.
    private var tabsBack: (() -> Void)? {
        let paths = sectionPaths
        let home = sections.contains(.home) ? AppSection.home : store.openingSection
        let destination = backStaysInApp ? store.openingSection : home
        // A home section inside More has no tab of its own. Keep the classic bar's exit at the
        // root, but let Back unwind More's stack (including Settings) before handing it to tvOS.
        let canExit = !backStaysInApp && (store.section == home || tvMore.contains(home))
        if canExit && paths.path(for: store.section).path.isEmpty { return nil }
        return {
            // Read again at the press, since a previous Back may already have removed a page.
            let stack = paths.path(for: store.section)
            if !stack.path.isEmpty { stack.path.removeLast() }
            else if !canExit && store.section != destination { store.section = destination }
        }
    }
    #endif

    #if os(iOS)
    @available(iOS 18, *)
    @TabContentBuilder<AppSection> private func sectionTabs(topBar: [AppSection]) -> some TabContent<AppSection> {
        ForEach(tabs) { item in
            // The page is the section's own: iOS 18 keeps a tab's page by its place in the bar, so a section the
            // tab bar editor put in another's place (Novels for Favorites) got a stack whose links pushed
            // nothing (#1012, #1115). iOS 26 and 27 didn't.
            Tab(value: item) { tabPage(item).id(item).tint(Brand.accent) } label: { tabLabel(item) }
                .badge(tabBadge(item))
                // The iPad's top bar shows the first sections it has room for; the rest stay in the sidebar,
                // which lists every section, and the viewer can drag them into the bar (#4116). Edit Tab Bar in
                // Settings sets the sidebar's order.
                .customizationID(item.rawValue)
                // The section on screen too: with it hidden there, the bar showed the sidebar's section, named after the
                // app, in its place (#8456).
                .defaultVisibility(topBar.contains(item) || item == store.section ? .automatic : .hidden, for: .tabBar)
                .customizationBehavior(.disabled, for: .sidebar)
        }
    }
    #else
    @available(tvOS 26, *)
    @TabContentBuilder<AppSection> private func sectionTabs() -> some TabContent<AppSection> {
        ForEach(tabs) { item in
            Tab(value: item) { tabPage(item).id(item).tint(Brand.accent) } label: { tabLabel(item) }
        }
    }
    #endif

    #if os(iOS)
    private var ipadPlacement: IPadSidebarPlacement {
        IPadSidebarPlacement(rawValue: sidebarPlacementRaw) ?? .standard
    }
    private var effectiveStartsInTopBar: Bool {
        ipadPlacement.startsInTopBar(remembered: startsInTopBar)
    }
    #endif

    /// The tab view's selection: a section kept in More selects More. Search for a video from a page in More set
    /// `store.section` to Global Search for one update before it was moved into More's stack; a selection with no tab
    /// detached the More tab's pages from the app's environment, and the next page pushed there stopped the app
    /// ("No Observable object of type Store found", #2793, #3845).
    /// One switched off everywhere keeps the tab it opens over (`opensOverPage`).
    private var tabSelection: Binding<AppSection> {
        Binding(get: { [tabs, store, inMoreTab] in
            let section = store.section
            if tabs.contains(section) { return section }
            if !inMoreTab.contains(section), tabs.contains(store.previousSection) { return store.previousSection }
            return tabs.contains(.more) ? .more : section
        }, set: { [store] in store.section = $0 })
    }

    @ViewBuilder private var tabView: some View {
        if #available(iOS 18, tvOS 26, *) {
            #if os(iOS)
            let topBar = phoneTabs ? tabs : self.topBar
            #endif
            TabView(selection: tabSelection) {
                #if os(iOS)
                // Never inside a `TabSection`, though only there does iPadOS let the sidebar's Edit reorder them (tg 37020):
                // with a page that scrolls in a section's tab, a sheet opened from a full-screen cover closes by itself, and
                // on iPadOS 26 the cover's page starts again. The novel reader's Contents did both (#8890).
                sectionTabs(topBar: topBar)
                #else
                sectionTabs()
                #endif
            }
            .tabViewStyle(.sidebarAdaptable)
            #if os(iOS)
            // A new tab view for each tab set, as on iOS 17 below. SwiftUI keeps the tabs not opened yet on one placeholder
            // page, so a tab that joined the bar while the app ran (the Holidays tab, or one from Edit Tab Bar) could share
            // it with another: it drew that tab's icon (two Sources icons, tg 40148), or the app stopped ("UIViewController
            // cannot be shared between multiple UITab", report c074ce5803ae). Pages pushed on a tab stay: their stacks are
            // kept outside the tab view. Phones only: an iPad's tabs also change with every resize between its sidebar
            // and the phone's bar.
            .id(UIDevice.current.userInterfaceIdiom == .phone ? tabs : [])
            .tabViewCustomization(topBarCustomization)
            .modifier(TabBarTint())
            // iPadOS opened with the sidebar every time, whichever the viewer had switched to (#4117, #10919). Record
            // the choice when leaving the foreground or terminating, apply it to UITabBarController on launch as well
            // as through defaultAdaptableTabBarPlacement, and honor an explicit Settings › Appearance override.
            .defaultAdaptableTabBarPlacement(effectiveStartsInTopBar ? .tabBar : (ipadPlacement == .sidebar ? .sidebar : .automatic))
            .onAppear {
                guard !appliedLaunchPlacement else { return }
                appliedLaunchPlacement = true
                let topBar = effectiveStartsInTopBar
                guard ipadPlacement != .remember || topBar else { return }
                DispatchQueue.main.async { AdaptableTabPlacement.apply(topBar: topBar) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active, let topBar = AdaptableTabPlacement.showsTopBar() { startsInTopBar = topBar }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                if let topBar = AdaptableTabPlacement.showsTopBar() { startsInTopBar = topBar }
            }
            .onChange(of: sidebarPlacementRaw) { _, _ in
                AdaptableTabPlacement.apply(topBar: effectiveStartsInTopBar)
            }
            #endif
        } else {
            // tvOS 17 and iOS 17 have no Tab or sidebar: the classic tab bar, along the top on Apple TV and at the
            // bottom on iPad too. tvOS 18 gets it as well: its sidebar, which our sections are too many to fit in a bar
            // along the top, can't be reached from a page: once focus left it, neither Back nor Left brought it back, so
            // the viewer was stuck in that section (#1315). tvOS 26 fixed that.
            TabView(selection: tabSelection) {
                ForEach(tabs) { item in
                    tabPage(item).tabItem { tabLabel(item) }.tag(item)
                        #if os(iOS)
                        .badge(tabBadge(item))
                        #endif
                }
            }
            #if os(iOS)
            // iOS 17's classic tab bar crashes (SIGTRAP inside SwiftUI) on the first tap of a tab that the tab bar
            // editor moved to another place, such as Global Search dragged to the front or Discover after Watch Now
            // left the bar (#1231). A new tab bar for each tab set has nothing stale to tap. The set changes only
            // when the viewer edits it, a section is hidden or shown, or the size class changes.
            .id(tabs)
            #endif
        }
    }

    @ViewBuilder private func tabPage(_ item: AppSection) -> some View {
        if item == .more {
            @Bindable var moreStack = moreStack
            NavigationStack(path: Binding(get: { moreStack.path }, set: { path in
                #if os(iOS)
                // Back from a search hosted in More returns to the tab it came from (#6852). Change the section in
                // the path's setter, before SwiftUI draws: observing the emptied path afterwards let one update draw
                // More's root first, so the detail page flashed back through the More list on its way home.
                if path.isEmpty, !moreStack.path.isEmpty, let origin = moreReturnsTo {
                    moreReturnsTo = nil
                    if store.section == .more { store.section = origin }
                }
                #endif
                moreStack.path = path
            })) {
                content(.more).blendingTabBar().keepsTabBar().routeDestinations()
                    // Any section can be moved into More, so any can be pushed here.
                    .navigationDestination(for: AppSection.self) { section in
                        content(section).tvDefaultControls().blendingTabBar().keepsTabBar().environment(\.coverZoomSpace, covers).onAppear {
                            // Also a section tapped in More's own list, which never went through `openInMore`: with
                            // Global Search still noted from before, the next search kept that section up (#8549).
                            moreSection = section
                            ScreenTrail.inMore(section)
                            // A stack kept under another tab is not the page open now (#10550).
                            if store.section == .more { store.noteOpenedPage(section) }
                            if section == .settings || section == .home { noteSettingsReturn("morePage \(section) appear") }
                        }
                        .onDisappear {
                            if section == .settings || section == .home { noteSettingsReturn("morePage \(section) disappear") }
                        }
                    }
            }
            .environment(\.openRoute, moreStack.opener)
            .environment(\.swapRoute, moreStack.swapper)
            .agentPages(accepts: { $0 == .more || inMoreTab.contains($0) }) { moreStack.path.append($0) }
            .onAppear {
                moreShown = true
                // Back on More with a page still up there, which a detail page over it may keep from appearing.
                if store.section == .more, !moreStack.path.isEmpty { store.noteOpenedPage(moreSection) }
            }
            .onChange(of: moreStack.path.count) { before, after in
                if after == 0 { ScreenTrail.inMore(nil) }
                if moreSection == .settings || moreSection == .home {
                    noteSettingsReturn("moreStack \(before)->\(after)")
                }
            }
        } else { RouteStack(section: item, stack: sectionPaths.path(for: item)) { content(item).tvDefaultControls() } }
    }

    /// The sections the More tab shows, whose pages the assistant opens on its stack.
    private var inMoreTab: [AppSection] {
        #if os(iOS)
        phoneTabs ? inMore : []
        #elseif os(tvOS)
        tvMore
        #else
        []
        #endif
    }

    private func noteSectionTrail(_ previous: AppSection, _ section: AppSection) {
        let trailed: Set<AppSection> = [.settings, .home, .more]
        if trailed.contains(previous) || trailed.contains(section) { noteSettingsReturn("section \(previous)->\(section)") }
    }
    private func noteTabsTrail(_ before: [AppSection], _ after: [AppSection]) {
        let old = before.map(\.rawValue).joined(separator: ","), new = after.map(\.rawValue).joined(separator: ",")
        noteSettingsReturn("tabs \(old)->\(new)")
    }
    private func noteMoreTrail(_ before: AppSection, _ after: AppSection) {
        let trailed: Set<AppSection> = [.settings, .home]
        if trailed.contains(before) || trailed.contains(after) { noteSettingsReturn("moreSection \(before)->\(after)") }
    }

    /// One line of the settings-return trail. #10119 (Apple TV: Back from Settings and the top row of
    /// section buttons is gone until the app is quit) and #9693 (iPhone: Watch Now blank after returning
    /// from Settings, until a restart) were each tried once by the maintainer without reproducing, and
    /// neither diagnostic log held an error, so the next report has to say where navigation stood when it
    /// happened. The two symptoms differ by platform and are not proven to share a cause; the trail is
    /// one mechanism with two faces, and either face can be dropped on its own. Page kinds only: section
    /// and tab names and stack depths, never a setting's value or what a page shows. `resolved` is what
    /// `tabSelection` hands the tab view, which differs from `section` when the section has no tab of its
    /// own — that difference, a stack left deep, a More stack whose section disagrees with its page, a
    /// tab set that changed in Settings, and a root page that never appears again each point at a
    /// different layer, and the log held none of them.
    private func noteSettingsReturn(_ event: String) {
        let depths = "settings=\(sectionPaths.path(for: .settings).path.count)"
            + " home=\(sectionPaths.path(for: .home).path.count) more=\(moreStack.path.count)"
        Diagnostics.shared.record(.info, "nav", "settings-return \(event) section=\(store.section)"
            + " resolved=\(tabSelection.wrappedValue) moreSection=\(moreSection)"
            + " tabs=\(tabs.map { "\($0)" }.joined(separator: ","))"
            + " inMore=\(inMoreTab.map { "\($0)" }.joined(separator: ",")) depths \(depths)")
    }

    /// Whether `section` is a page with neither a tab nor a place in More.
    private func opensOverPage(_ section: AppSection) -> Bool {
        switch section {
        case .more, .messages, .nowPlaying, .incognito, .festival, .activity1, .activity2, .activity3: false
        default: !tabs.contains(section) && !inMoreTab.contains(section)
        }
    }

    /// Opens `section` in More. Pages already on More's stack are kept when the viewer returns from another tab,
    /// so a video's detail page is still there after playback; only a first visit starts from the section root.
    private func openInMore(_ section: AppSection) {
        guard section != .incognito else { return }
        #if os(tvOS)
        guard tvMore.contains(section) else { return }
        #elseif os(iOS)
        guard phoneTabs, inMore.contains(section) else { return }
        #endif
        if moreSection == section, !moreStack.path.isEmpty {
            store.section = .more
            store.noteOpenedPage(section)
            return
        }
        moreSection = section
        // A More stack that has been on screen stays loaded under another tab. Replacing its path from there pushed the
        // page into a hidden navigation stack, and that page never drew: Music Settings' Music Sources opened a blank
        // page with only a large "Sources" title, whatever the page held (#7194, #7379, #7370, #7560). More is selected
        // first and the page pushed once its stack is on screen. A stack never shown is built with the path as it is,
        // so a launch page kept in More still opens without a push.
        if moreShown, store.section != .more {
            store.section = .more
            Task { @MainActor in
                guard store.section == .more else { return }
                // The page being replaced may have appeared in between and noted itself.
                moreSection = section
                moreStack.path = NavigationPath([section])
            }
            return
        }
        moreStack.path = NavigationPath([section])
        store.section = .more
    }

    #if os(iOS)
    /// The shortcuts whose destination shows. One the viewer switched off in Hide or Show Sections still shows:
    /// hiding a section takes it out of the tab bar and More, but a long-press shortcut picked for it is the
    /// viewer's own way back in (#10363). One the app itself keeps out (automaticHiddenSections: nothing to
    /// show there yet, or Cloud Files inside Sources) still offers nothing.
    private var shownTabActions: TabLongPressActions {
        let unavailable = Set(store.automaticHiddenSections.map(\.rawValue))
        let kept = TabLongPressActions(stored: storedTabActions).targets.mapValues { value in
            value.split(separator: ",").map(String.init).filter { !unavailable.contains($0) }.joined(separator: ",")
        }
        return TabLongPressActions(kept)
    }

    /// Opens the destination of a long-press tab shortcut (#9361), from More's menu or a tab's own action.
    private func openShortcut(_ section: AppSection) {
        guard phoneTabs, !store.automaticHiddenSections.contains(section) else { return }
        switch section {
        case .incognito: Incognito.shared.toggle()
        case .nowPlaying: store.music.presentsPlayer = true
        default:
            if inMore.contains(section) {
                moreReturnsTo = nil
                openInMore(section)
            } else if store.hiddenSections.contains(section) {
                // Switched off everywhere, so it has no tab and no place in More to select: it opens over the
                // page the viewer is on and Back returns there, like a button to a switched-off section (#9493,
                // #10363). Setting store.section instead would leave it unopened for the sections
                // opensOverPage leaves out, such as Messages.
                let under = tabs.contains(store.section) ? store.section : tabs.first ?? .home
                sectionPaths.path(for: under).opener(Route { AnyView(SectionPage(section: section).tvDefaultControls()) })
            } else {
                store.section = section
            }
        }
    }
    #endif

    @ViewBuilder private func tabLabel(_ item: AppSection) -> some View {
        #if os(tvOS)
        // tvOS tab labels have no badges: Incognito says whether it is on in its name.
        if item == .nowPlaying { MusicTabLabel() }
        else if item == .incognito { Label(Incognito.shared.isOn ? L10n.text("Incognito: On") : L10n.text("Incognito: Off"), systemImage: Incognito.shared.isOn ? item.icon : "eye.fill") }
        else { Label(item.title, systemImage: item.icon) }
        #else
        // Only the title changes, so the tab bar updates in place; VoiceOver still reads the name. The icon is the one
        // picked in Edit Tab Bar › Icons, if any (#5525): the bar draws symbols, so a Kubai pick shows its symbol here.
        Label { Text(phoneTabs && !showsTabLabels ? "" : item.title) } icon: {
            Image(systemName: item.symbol(in: TabIconChoices(stored: storedTabIcons)))
        }
            .accessibilityLabel(item.title)
        #if os(iOS)
            .accessibilityIdentifier("root.tab." + item.rawValue)
        #endif
        #endif
    }

    #if os(iOS)
    // tvOS tab bars have no badges; there the launch sheet and Settings carry the news.
    private func tabBadge(_ item: AppSection) -> Text? {
        if item == .incognito { return Incognito.shared.isOn ? Text(L10n.text("On")) : nil }
        // A new holiday whose tab is inside More, until its page is opened: a present, which
        // `TabBadgeSymbol` draws, as a tab's badge takes text only.
        if item == .more, phoneTabs, Festivals.shared.isNew, inMore.contains(.festival) { return Text(verbatim: TabBadgeSymbol.placeholder) }
        return showsUpdateBadge(item) && !updates.available.isEmpty ? Text(L10n.text("New")) : nil
    }

    /// iPad, full width: the sections the top bar shows until the viewer changes it, the first of the sidebar's order
    /// that fit. With every section it scrolled sideways (#4116).
    private var topBar: [AppSection] { Array(sections.prefix(IPadTopBar.slots(sections, width: tabsWidth))) }

    /// iPadOS's own changes to the top bar, kept across launches for the order they were made to: once Edit Tab Bar changes
    /// the order, they go and the bar starts again from its first sections. A section shown or hidden keeps them.
    @available(iOS 18, *)
    private var topBarCustomization: Binding<TabViewCustomization>? {
        guard !phoneTabs else { return nil }
        let order = PhoneTabs.sidebar(stored: storedTabs).map(\.rawValue)
        return Binding(get: { IPadTopBar.customization(storedTopBar, order: order) },
                       set: { storedTopBar = IPadTopBar.stored($0, order: order) })
    }

    /// Software Update lives in Settings, so More carries the badge only while Settings is inside it.
    private func showsUpdateBadge(_ item: AppSection) -> Bool {
        item == .more ? phoneTabs && inMore.contains(.settings) : item.showsUpdateBadge
    }
    #endif
    #endif


    @ViewBuilder private func content(_ section: AppSection) -> some View {
        #if DEBUG
        if QALaunch.overrides(section) { QALaunch.page(for: section, store: store) } else { sectionRoot(section) }
        #else
        sectionRoot(section)
        #endif
    }

    @ViewBuilder private func sectionRoot(_ section: AppSection) -> some View {
        if section == .more {
            // Only the phone's tab bar and the tab bar on tvOS 17 and 18 have a More tab.
            #if os(iOS)
            MoreView()
            #elseif os(tvOS)
            TVMoreView(sections: tvMore)
            #else
            EmptyView()
            #endif
        } else {
            SectionPage(section: section)
            #if !os(macOS)
                // The settings-return trail's other end: a Settings or Watch Now root showing or leaving,
                // with the stack depth at that moment — a page pushed over it, Back popping to it, and
                // leaving the section altogether read differently there (see `noteSettingsReturn`).
                .onAppear {
                    if section == .settings || section == .home { noteSettingsReturn("root \(section) appear") }
                }
                .onDisappear {
                    if section == .settings || section == .home { noteSettingsReturn("root \(section) disappear") }
                }
            #endif
        }
    }
}

/// A section's own page, as its tab shows it, More pushes it, or a heading on another page opens it (`SectionOpener`).
struct SectionPage: View {
    let section: AppSection
    var body: some View {
        #if os(macOS)
        // The Mac's panel opens beside any page, so every page has the toolbar's sparkles. No page draws a toolbar band:
        // its buttons float over the page, as on Discover. Watch Now and Discover set their own, for their heroes.
        if section == .home || section == .discover { marked.assistantEntry(section) }
        else { marked.assistantEntry(section).bandlessToolbar() }
        #else
        if section == .home || section == .discover || section == .music { marked.assistantEntry(section) } else { marked }
        #endif
    }
    /// Every section's page carries the reminder while incognito is on (#3021).
    private var marked: some View { page.incognitoIndicator() }
    @ViewBuilder private var page: some View {
        switch section {
        case .home: HomeView()
        case .discover:
            #if os(iOS)
            LayoutPage(page: .explore) { DiscoverView() }
            #else
            DiscoverView()
            #endif
        case .search: GlobalSearchView()
        case .live: LiveView()
        case .music: MusicView()
        case .podcasts: PodcastsView()
        case .audiobooks: NovelShelfView(onlyAudio: true)
        case .radio: RadioView()
        case .manga: MangaView()
        case .novels: NovelView()
        case .rss: FeedView()
        case .sites: SourcesLibraryView()
        case .files: CloudFilesView()
        case .favorites: FavoritesView()
        case .downloads: DownloadsView()
        case .history: PlaybackHistoryView()
        case .settings: SettingsView()
        case .messages: MessagesView()
        case .festival: FestivalSectionPage()
        case .activity1, .activity2, .activity3: ActivitySectionPage(section: section)
        // Not pages: their tabs and rows act in place (Incognito switches, Now Playing opens the player).
        case .nowPlaying, .more, .incognito: EmptyView()
        }
    }
}

extension EnvironmentValues {
    /// The sections the phone's tab bar leaves to More. Empty where every section has a tab or a sidebar row.
    @Entry var sectionsInMore: [AppSection] = []
}

/// Opens a section from a heading on a page, such as Watch Now's "Continue Watching ›". A section with a tab of its own is
/// selected. One the phone keeps in More is pushed onto the page's own stack, so Back returns to the page: selecting it
/// moved the app to the More tab with the section on top, and Back from there landed on More's list (#700).
@MainActor struct SectionOpener: DynamicProperty {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.sectionsInMore) private var inMore
    func callAsFunction(_ section: AppSection) {
        if inMore.contains(section), let openRoute {
            openRoute(Route { AnyView(SectionPage(section: section).tvDefaultControls()) })
        } else {
            store.section = section
        }
    }
}

#if os(tvOS)
/// The More tab on tvOS 17 and 18: the sections that did not fit in the tab bar.
private struct TVMoreView: View {
    let sections: [AppSection]
    var body: some View {
        List(sections) { section in
            if section == .incognito { IncognitoTVRow() }
            else { NavigationLink(value: section) { Label(section.title, systemImage: section.icon) } }
        }
        // The rows at Settings' width on the app's navy canvas, instead of the system's grey across the screen.
        .frame(maxWidth: Layout.settingsWidth)
        .frame(maxWidth: .infinity)
        .background { Backdrop() }
        .navigationTitle(AppSection.more.title)
    }
}

/// A pushed page with no focusable content cannot receive Back. Supply a focus target only
/// when the focus engine found nothing after the push, so normal pages keep their focus order.
/// The same target returns when a page that had focus loses it to nothing — its focused row
/// was removed by a refresh, say — since Back then leaves the app instead of returning one
/// level, and Back Stays in the App only hears presses made on the sidebar (#11357, #10869).
private struct TVEmptyPageBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var pageFocused: Bool
    @State private var needed = false
    @State private var receivedFocus = false

    func body(content: Content) -> some View {
        // A line along the top, not the whole page: content that arrives later is then below it and takes focus as usual.
        content.focused($pageFocused).background(alignment: .top) {
            if needed {
                Color.clear.frame(height: 1).loadingFocus(takeFocus: true) { dismiss() }
            }
        }.task(id: pageFocused) {
            guard !pageFocused else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            guard !pageFocused else { return }
            // UIKit can still report the button on the previous page as focused. Check the
            // destination itself, and leave a viewer who already moved to the sidebar alone:
            // after focus was received, only a press with nothing focused anywhere is ours.
            needed = !receivedFocus || Self.nothingFocused
        }
        .onChange(of: pageFocused) { if pageFocused { receivedFocus = true; needed = false } }
    }

    /// Whether the focus engine has no focused item at all, as opposed to focus resting on
    /// the sidebar or a previous page, which keeps its own Back.
    private static var nothingFocused: Bool {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.isKeyWindow {
                return UIFocusSystem.focusSystem(for: window)?.focusedItem == nil
            }
        }
        return false
    }
}

/// Back with focus on tvOS 17 and 18's tab bar along the top, which is UIKit's: SwiftUI's `onExitCommand` never hears
/// it there, so the press left the app from any section (tg 37641). A recognizer takes it when the bar has focus and
/// `RootView` has somewhere to go back to; with nowhere (Watch Now) it lets the press through and Back leaves as usual.
/// Presses from the pages are left alone, so Back there still moves up to the bar.
@MainActor private final class TopTabBarBack: NSObject, UIGestureRecognizerDelegate {
    static let shared = TopTabBarBack()
    /// Where Back goes now, asked when it comes (`RootView.tabsBack`).
    private var action: () -> (() -> Void)? = { nil }
    private var taken: (() -> Void)?
    private let back = UITapGestureRecognizer()
    private weak var bar: UITabBar?

    override private init() {
        super.init()
        back.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        back.delegate = self
        back.addTarget(self, action: #selector(pressedBack))
    }

    func install(_ action: @escaping () -> (() -> Void)?) {
        self.action = action
        attach()
        // The tab bar controller can join the window after the tab view appears.
        DispatchQueue.main.async { self.attach() }
    }

    private func attach() {
        guard bar == nil else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let tabs = Self.tabBarController(in: window.rootViewController) else { continue }
                tabs.tabBar.addGestureRecognizer(back)
                bar = tabs.tabBar
                return
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard let bar, let focused = UIFocusSystem.focusSystem(for: bar)?.focusedItem as? UIView,
              focused.isDescendant(of: bar) else { return false }
        taken = action()
        return taken != nil
    }

    @objc private func pressedBack() {
        taken?()
        taken = nil
    }

    private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tabs = controller as? UITabBarController { return tabs }
        for child in controller.children { if let tabs = tabBarController(in: child) { return tabs } }
        return nil
    }
}
#endif

#if !os(macOS)
/// What the player cover shows; the same presentation whichever channel it holds.
struct PlayerSlot: Identifiable {
    let channel: Channel
    var id: String { "player" }
}
#endif

private struct PlayerPresentation: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var playing: Channel?
    func body(content: Content) -> some View {
        #if os(macOS)
        // The window follows the store itself: a library window closed while a video plays mustn't take it along (#2107).
        content.onAppear { PlayerWindowController.shared.follow(store) }
        #else
        // One presentation while anything plays: the next episode replaces the channel inside the player.
        // Keyed by the channel, every change dismissed the player and presented a new one, so even a
        // queued episode would stop and load.
        // An iPhone watch page plays its own video at the top of the page (`VideoDetailView`).
        // A catalog search sheet on screen presents the player itself: a cover from here is under that sheet,
        // and presenting over it tears the sheet down, so the viewer lands back on the page under it (#1618).
        content.fullScreenCover(item: Binding(get: { store.playsInWatchPage(playing) || !store.catalogSearchSheets.isEmpty ? nil : playing.map(PlayerSlot.init) },
                                              set: { if $0 == nil, !store.playsInWatchPage(playing) { playing = nil } }), onDismiss: {
            #if os(iOS)
            // Wait for the cover to close before presenting Now Playing. A floating video is still playing.
            if playing == nil, !store.videoFloats { store.music.returnFromMusicVideo() }
            #endif
        }) {
            // Handed in: the iPad app on a Mac presents a full-screen cover without the presenter's environment
            // objects, and every video stopped the app there ("No Observable object of type Store found").
            PlaybackView(channel: $0.channel).environment(store)
            #if os(iOS)
            // The standalone cover sits outside the main tab controller on iOS 17/18 (#3070).
                .background { HoldTabBarHidden(usesPresentingTabBar: true) }
            #endif
        }
        #if os(iOS)
        // Closing the floating window itself dismisses no cover. Returning it to full screen sets playing first.
        .onChange(of: FloatingPlayback.shared.parked?.channel) { previous, current in
            if let previous, current == nil, playing == nil, store.music.stoppedForMusicVideo(previous) {
                store.music.returnFromMusicVideo()
            }
        }
        #endif
        #endif
    }
}

#if os(macOS)
/// A device-local window preference, not a profile or a restored layout. Keep the previous width limits and default.
private enum MacSidebarWidthPreference {
    static let key = "mainWindow.sidebarWidth"
    static let minimum: CGFloat = 190
    static let standard: CGFloat = 216
    static let maximum: CGFloat = 260

    static func savedWidth() -> CGFloat {
        #if DEBUG
        // Isolated QA must not read or change the owner's window preferences, as for mainWindow.frame.
        if UserDefaults.standard.bool(forKey: "qaIsolatedData") { return standard }
        #endif
        guard let value = UserDefaults.standard.object(forKey: key) as? NSNumber, value.doubleValue.isFinite else { return standard }
        return min(maximum, max(minimum, CGFloat(value.doubleValue)))
    }

    /// Allow half a point of rounding at the native divider, not a squeezed or collapsed column.
    static func measuredWidth(_ width: CGFloat) -> CGFloat? {
        guard width.isFinite, width >= minimum - 0.5, width <= maximum + 0.5 else { return nil }
        return min(maximum, max(minimum, width.rounded()))
    }
}

/// Watches the native split view that actually contains this sidebar, without replacing its delegate or its gestures.
/// NSViewRepresentable marks the pane so another split view (the assistant's inspector, or one inside a page) cannot
/// write the preference. If the containing view cannot be identified, leave the previous width intact.
private struct MacSidebarWidthObserver: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.finish(); view.stop() }

    final class Anchor: NSView {
        private struct Sample {
            let width: CGFloat
            let splitWidth: CGFloat
            let windowWidth: CGFloat
        }
        private var pending: Sample?
        private weak var pendingSplit: NSSplitView?
        private var timer: Timer?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaIsolatedData") { return }
            #endif
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(resized), name: NSSplitView.didResizeSubviewsNotification, object: nil)
            center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
            center.addObserver(self, selector: #selector(closing), name: NSApplication.willTerminateNotification, object: nil)
        }

        private var enclosingSplit: NSSplitView? {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView { return split }
                ancestor = view.superview
            }
            return nil
        }

        private func sample(in split: NSSplitView) -> Sample? {
            guard let window, split.window === window, !window.inLiveResize, split.isVertical,
                  split === enclosingSplit, split.arrangedSubviews.count > 1,
                  let pane = split.arrangedSubviews.first, isDescendant(of: pane),
                  !pane.isHiddenOrHasHiddenAncestor, !split.isSubviewCollapsed(pane),
                  let width = MacSidebarWidthPreference.measuredWidth(pane.frame.width) else { return nil }
            return Sample(width: width, splitWidth: split.frame.width, windowWidth: window.frame.width)
        }

        @objc private func resized(_ notification: Notification) {
            // Only a drag of this divider counts: the button is down with the pointer on the pane's edge. Layout, window
            // resizing and the sidebar button move it too, with the pointer elsewhere or no button down.
            guard let split = notification.object as? NSSplitView, split === enclosingSplit, dragsDivider(of: split) else { return }
            timer?.invalidate(); timer = nil
            pending = sample(in: split)
            pendingSplit = pending == nil ? nil : split
            if pending != nil { schedule() }
        }

        private func dragsDivider(of split: NSSplitView) -> Bool {
            guard NSEvent.pressedMouseButtons & 1 != 0, let window, let pane = split.arrangedSubviews.first else { return false }
            let pointer = split.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            // At the narrowest and widest the pointer runs on ahead of the divider.
            let edge = pane.frame.maxX, width = pane.frame.width
            if width <= MacSidebarWidthPreference.minimum + 0.5 { return pointer.x < edge + 12 }
            if width >= MacSidebarWidthPreference.maximum - 0.5 { return pointer.x > edge - 12 }
            return abs(pointer.x - edge) < 12
        }

        private func schedule() {
            // Coalesce the resize notifications from a drag, instead of making a defaults write for every frame.
            timer = Timer.scheduledTimer(timeInterval: 0.15, target: self, selector: #selector(settled), userInfo: nil, repeats: false)
        }
        @objc private func settled(_ timer: Timer) {
            self.timer = nil
            if NSEvent.pressedMouseButtons & 1 != 0, pending != nil { schedule(); return }
            finish()
        }
        @objc private func closing(_ notification: Notification) { finish() }

        func finish() {
            timer?.invalidate(); timer = nil
            defer { pending = nil; pendingSplit = nil }
            // Discard a sample if the pane was hidden, squeezed or replaced before the drag settled. In particular a
            // pending width must not be saved when a narrow window or reading mode changes the native layout.
            guard NSEvent.pressedMouseButtons & 1 == 0, let pending, let split = pendingSplit,
                  let current = sample(in: split), current.width == pending.width,
                  abs(current.splitWidth - pending.splitWidth) < 0.5,
                  abs(current.windowWidth - pending.windowWidth) < 0.5 else { return }
            if UserDefaults.standard.object(forKey: MacSidebarWidthPreference.key) as? Double != Double(current.width) {
                UserDefaults.standard.set(Double(current.width), forKey: MacSidebarWidthPreference.key)
            }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            timer?.invalidate(); timer = nil
            pending = nil; pendingSplit = nil
        }
    }
}

/// Content-first sidebar: grouped rows, neutral selection, and ⌘1–⌘8 to switch sections.
private struct MacSidebar: View {
    @Environment(Store.self) private var store
    @Environment(Updates.self) private var updates
    @State private var settingsCollapsed = false
    /// The section on screen was chosen again: setting the same section changes nothing, so the pushed pages stayed.
    /// False when its first page was already there.
    let reselect: () -> Bool
    /// Selecting a Settings category returns to the root form before changing its visible group.
    let openSettingsCategory: (MacSettingsCategory) -> Void
    private var groups: [(title: String, items: [AppSection])] {
        let groups: [(title: String, items: [AppSection])] = [(L10n.text("Browse"), [.home, .discover, .search, .live, .music, .manga, .novels, .sites, .files]),
                                                             (L10n.text("Library"), [.history, .favorites, .downloads, .incognito, .settings])]
        #if DEBUG
        // QA: `-qaAllSections 1` lists every section the sidebar can show (Cloud Files is never listed), for screenshots.
        if UserDefaults.standard.bool(forKey: "qaAllSections") { return groups.map { (title: $0.title, items: $0.items.filter { $0 != .files }) } }
        #endif
        let shown = groups.map { (title: $0.title, items: $0.items.filter { !store.hiddenSections.contains($0) }) }
        // The Holidays tab ends Library, or leads Browse, while a holiday lasts.
        // The website's own tabs do the same, wherever the feed puts them.
        let visiting = Festivals.shared.placing([.home]), home = visiting.firstIndex(of: .home) ?? 0
        return [(title: shown[0].title, items: visiting[..<home] + shown[0].items), (title: shown[1].title, items: shown[1].items + visiting[(home + 1)...])]
    }

    var body: some View {
        let sections = groups
        let ordered = sections.flatMap(\.items)
        let showsCategories = store.section == .settings && !settingsCollapsed
        let decor = ColorThemes.shared.current.palette.regions?.decor
        let highlight = ColorThemes.shared.tintsChrome ? Brand.accent.opacity(0.2) : Color.primary.opacity(0.11)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(sections, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(decor == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Brand.accent.opacity(0.85)))
                            .padding(.horizontal, 10).padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { item in
                            // Incognito is a switch in the list, never the page on screen (#3021).
                            let toggles = item == .incognito
                            let selected = !toggles && store.section == item
                            let index = ordered.firstIndex(of: item)
                            let row = SidebarRow(section: item, selected: selected,
                                                 switchedOn: toggles ? Incognito.shared.isOn : nil,
                                                 expanded: item == .settings ? showsCategories : nil,
                                                 decor: decor.map { $0[(index ?? 0) % $0.count] },
                                                 badge: item.showsUpdateBadge && !updates.available.isEmpty,
                                                 shortcut: index.flatMap { $0 < 9 ? Character(String($0 + 1)) : nil }) {
                                if toggles { Incognito.shared.toggle() }
                                else if selected {
                                    // On its first page already, Settings folds its categories away, or brings them back.
                                    if !reselect(), item == .settings { settingsCollapsed.toggle() }
                                }
                                else { store.section = item }
                            }
                            // Open, Settings leaves the light to the category chosen under it: two said the same thing.
                            .macSelected(selected && !(item == .settings && showsCategories), id: item.rawValue, in: "section")
                            .contextMenu { if toggles { IncognitoScopeToggles() } }
                            if item == .settings {
                                // Keep the fading categories inside Settings as Holidays and other rows move up.
                                VStack(alignment: .leading, spacing: 2) {
                                    row
                                    if showsCategories {
                                        settingsCategories
                                            .macHighlights(["category"], color: highlight, radius: 8)
                                            .padding(.leading, 16)
                                            .transition(ContinuousMotion.panelTransition)
                                    }
                                }
                                .clipped()
                            } else { row }
                        }
                    }
                }
            }
            .animation(ContinuousMotion.settle, value: showsCategories)
            .macHighlights(["section"], color: highlight, radius: 8)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 20)
        }
        .scrollIndicators(.never)
        .onChange(of: store.section == .settings) { settingsCollapsed = false }
        .modifier(MacSidebarEdges(section: store.section))
        .padding(.bottom, SidebarStatus.height)
        .overlay(alignment: .bottom) { SidebarStatus() }
        .background { ThemedSidebarFill() }
    }

    private var settingsCategories: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(MacSettingsCategory.allCases) { category in
                MacSettingsCategoryRow(category: category, selected: store.macSettingsCategory == category) {
                    openSettingsCategory(category)
                }
                .macSelected(store.macSettingsCategory == category, id: category.rawValue, in: "category")
            }
        }
    }
}

private struct MacSidebarEdges: ViewModifier {
    let section: AppSection
    /// How much of the list is still below, up to the taller fade: the last row is clear once it is in.
    @State private var below: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(44, max(0, (geometry.contentSize.height - geometry.visibleRect.maxY).rounded()))
            } action: { _, left in below = left }
            // For "the sidebar jumps in Music and Settings" (#11732, macOS 15): the space above the list should never change.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.top.rounded() } action: { old, new in
                Diagnostics.shared.record(.info, "nav", "sidebar top \(Int(old)) -> \(Int(new)) section=\(section)")
            }
            // Keep rows below the window controls and fade them out above the version (#10022).
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 6)
                    Rectangle()
                    // Span two rows even when the edge falls in a gap. At the end only the padding fades.
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 20 + below)
                }
            }
            .contentShape(Rectangle())
    }
}

private struct MacSettingsCategoryRow: View {
    let category: MacSettingsCategory
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let themed = ColorThemes.shared.tintsChrome
        Button(action: action) {
            HStack(spacing: 10) {
                // The line icons of the rows around it.
                Image("m-" + category.kubai)
                    .font(.system(size: 13))
                    .frame(width: 20)
                    .foregroundStyle(themed ? AnyShapeStyle(Brand.accent.opacity(selected ? 1 : 0.8))
                                     : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(category.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(themed && selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                // The chosen row's light is the list's (`macHighlights`), so it can slide from row to row.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((themed ? Brand.accent.opacity(0.08) : Color.primary.opacity(0.05)).opacity(hovering && !selected ? 1 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("settings.category." + category.rawValue)
    }
}

private struct SidebarRow: View {
    let section: AppSection
    let selected: Bool
    /// A row that is a switch (Incognito): whether it is on, shown as a small switch at its end.
    var switchedOn: Bool? = nil
    var expanded: Bool? = nil
    /// A mixed theme's icon colour for this row.
    var decor: Color? = nil
    var badge = false
    /// ⌘1–⌘9; sections past the ninth have none.
    let shortcut: Character?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        // Classic keeps the neutral rows; another theme draws the icons and the selection in its highlight.
        let themed = ColorThemes.shared.tintsChrome
        Button(action: action) {
            HStack(spacing: 10) {
                SidebarIcon(section: section, hovering: hovering)
                    .foregroundStyle(decor.map { AnyShapeStyle($0) } ?? (themed ? AnyShapeStyle(Brand.accent.opacity(selected ? 1 : 0.8))
                                     : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                    .frame(width: 20)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(themed && selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if badge { NewBadge() }
                if let expanded {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                if let switchedOn {
                    // The row is the button; the switch only shows the state. Its tint keeps the on/off difference
                    // readable on a dark sidebar, as in iOS Settings (#4109).
                    Toggle("", isOn: .constant(switchedOn)).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        .tint(switchedOn ? Color.green : Color.gray.opacity(0.65))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                // The chosen row's light is the list's (`macHighlights`), so it can slide from row to row.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((themed ? Brand.accent.opacity(0.08) : Color.primary.opacity(0.05)).opacity(hovering && !selected ? 1 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Move the whole row together. SidebarIcon suppresses animation between its hover frames.
        .geometryGroup()
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .keyboardShortcut(shortcut.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(expanded.map { L10n.text($0 ? "Expanded" : "Collapsed") }
                            ?? switchedOn.map { L10n.text($0 ? "On" : "Off") } ?? "")
    }
}

extension AppSection {
    /// The Mac sidebar's Kubai line icon (owner, 12-14), `s-<name>` in Config/macOS/Assets.xcassets/SidebarMotion. Only
    /// the Mac sidebar uses these; the tabs on the other platforms keep `icon`.
    fileprivate var sidebarKubai: String? {
        switch self {
        case .home: "rectangle-horizontal-play"
        case .discover: "compass"
        case .search: "search"
        case .live: "live"
        case .music: "music"
        case .manga: "book-open"
        case .novels: "book-text"
        case .rss: "rss"
        case .sites: "layout-grid"
        case .files: "folder"
        case .favorites: "heart"
        case .downloads: "circle-arrow-down"
        case .history: "history"
        case .settings: "sliders"
        case .incognito: "eye-off"
        case .messages, .podcasts, .audiobooks, .radio, .more, .nowPlaying, .festival, .activity1, .activity2, .activity3: nil
        }
    }
}

/// A sidebar row's icon: a Kubai line icon that plays its own Kubai motion (the one icons.kubai.design plays on hover)
/// when the pointer comes onto the row, selected or not, in a key window or not. Most motions play once and settle back
/// to rest; Live TV's and RSS's light up in a loop while the pointer stays and finish the round they are in when it
/// leaves. With Reduce Motion on, the icon stays still.
///
/// The icons are pictures rendered from the `kubai-icons` line set (stroke 1.5, as the menus' `m-` symbols) at 1x and
/// 2x, drawn as templates so they take the row's tint. At rest the row draws the still `s-<name>` (frame 0); while the
/// motion plays, a `TimelineView` on the display's refresh draws the frames of `s-<name>-motion1x`/`2x`
/// (60 fps, side by side in one grey + alpha strip) in the same 28-point square, so nothing jumps or moves, and nothing
/// ticks once it has stopped. A custom symbol at rest was tried: on a 1x display it is snapped to whole pixels and the
/// first frame landed half a pixel off it.
private struct SidebarIcon: View {
    let section: AppSection
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// When the motion started; nil at rest.
    @State private var start: Date?
    /// The pointer is on the row: a looping motion keeps going while it is.
    @State private var held = false

    var body: some View {
        Group {
            if let name = section.sidebarKubai {
                if let qa = Self.qaFrame, let motion = SidebarMotion.named(name, scale: displayScale) {
                    frame(motion.frames[min(qa, motion.frames.count - 1)])
                } else {
                    Image("s-" + name).renderingMode(.template)
                        .frame(width: SidebarMotion.side, height: SidebarMotion.side)
                        .opacity(start == nil ? 1 : 0)
                        .overlay {
                            if let start, let motion = SidebarMotion.named(name, scale: displayScale) {
                                // The frames are 60 fps: a faster display (120 Hz, 144 Hz) would draw each one again.
                                TimelineView(.animation(minimumInterval: 1 / SidebarMotion.fps)) { context in
                                    frame(motion.frame(at: context.date.timeIntervalSince(start)))
                                }
                            }
                        }
                }
            } else {
                Image(systemName: section.icon).font(.system(size: 13, weight: .semibold))
            }
        }
        // Laid out as a 13-point symbol was; the 28-point square spills over it so a motion has room to move.
        .frame(width: 18, height: 18)
        // The row's hover fade must not cross-fade the still and the frames.
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
        .onChange(of: hovering) { _, on in
            held = on
            guard on, !reduceMotion, let name = section.sidebarKubai, let motion = SidebarMotion.named(name, scale: displayScale)
            else { return }
            // A loop already going carries on; a one-shot motion starts again from the top, as on the website.
            if start == nil || !motion.loops { start = .now }
        }
        .onChange(of: reduceMotion) { _, on in if on { start = nil } }
        .task(id: start) {
            guard let start, let name = section.sidebarKubai, let motion = SidebarMotion.named(name, scale: displayScale) else { return }
            // Back to the still when the motion ends: once, or at the end of the round the pointer left in.
            repeat {
                let elapsed = Date.now.timeIntervalSince(start)
                let end = (elapsed / motion.duration).rounded(.down) * motion.duration + motion.duration
                try? await Task.sleep(for: .seconds(end - elapsed))
                if Task.isCancelled { return }
            } while motion.loops && held
            self.start = nil
        }
    }

    private func frame(_ image: CGImage) -> some View {
        Image(decorative: image, scale: displayScale >= 2 ? 2 : 1).renderingMode(.template)
            .frame(width: SidebarMotion.side, height: SidebarMotion.side)
            .allowsHitTesting(false)
    }

    /// QA (Debug): `-qaSidebarIconFrame N` holds every icon on frame N of its motion, for screenshots of the frames.
    private static let qaFrame: Int? = {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "qaSidebarIconFrame").flatMap(Int.init)
        #else
        return nil
        #endif
    }()
}

/// One icon's motion frames at one scale, cut from its strip on the first hover and kept for the session (about
/// 0.3 MB for a 2x strip).
@MainActor
private final class SidebarMotion {
    static let fps = 60.0
    /// The square the icon and its frames are drawn in, in points: the 17.5-point icon and room to move past it.
    static let side: CGFloat = 28
    private static var cache: [String: SidebarMotion] = [:]
    let frames: [CGImage]
    let loops: Bool
    var duration: Double { Double(frames.count) / Self.fps }

    private init?(asset: String, loops: Bool) {
        guard let data = NSDataAsset(name: asset)?.data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let strip = CGImageSourceCreateImageAtIndex(source, 0, nil), strip.height > 0 else { return nil }
        let side = strip.height
        frames = (0..<strip.width / side).compactMap { strip.cropping(to: CGRect(x: $0 * side, y: 0, width: side, height: side)) }
        guard !frames.isEmpty else { return nil }
        self.loops = loops
    }

    static func named(_ name: String, scale: CGFloat) -> SidebarMotion? {
        let asset = "s-\(name)-motion\(scale >= 2 ? 2 : 1)x"
        if let known = cache[asset] { return known }
        let motion = SidebarMotion(asset: asset, loops: name == "live" || name == "rss")
        cache[asset] = motion
        return motion
    }

    func frame(at elapsed: TimeInterval) -> CGImage {
        let index = max(0, Int(elapsed * Self.fps))
        return frames[loops ? index % frames.count : min(index, frames.count - 1)]
    }
}
#endif

struct SidebarStatus: View {
    static let height: CGFloat = 40
    /// "Version 1.0 (1)"; nil when the bundle carries no version (e.g. MARKETING_VERSION unset).
    private var version: String? {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String, !short.isEmpty else { return nil }
        let build = info?["CFBundleVersion"] as? String ?? ""
        let text = L10n.text("Version %@", short)
        return build.isEmpty || build == short ? text : "\(text) (\(build))"
    }
    var body: some View {
        if let version {
            // A mixed theme draws it as an editor's status bar, in a strip of its own colour.
            let regions = ColorThemes.shared.current.palette.regions
            Text(version)
                .font(.caption).monospacedDigit().lineLimit(1)
                .foregroundStyle(regions.map { AnyShapeStyle($0.onStatus) } ?? AnyShapeStyle(.tertiary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).frame(height: Self.height)
                .background { if let regions { regions.status } }
                .selectable()
        }
    }
}

/// A pushed page carried as a navigation-path value. View-destination `NavigationLink`s are not
/// recorded in a stack's path, so they survive clearing it; inside NavigationSplitView that left a
/// detail page covering the newly selected sidebar section.
struct Route: Hashable, @unchecked Sendable {
    /// The page's place on its stack: the same while it stays pushed, however often SwiftUI builds it (`routePage`).
    let id = UUID()
    /// The page's view type, named for error reports when the page shows (`ScreenTrail`); nil when unknown.
    var page: Any.Type? = nil
    /// The cover it was opened from, when the page grows out of it (`CoverZoom`).
    var cover: CoverZoom? = nil
    let build: @MainActor () -> AnyView
    static func == (lhs: Route, rhs: Route) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The page's type name without its generic arguments, past the wrappers a `@ViewBuilder` destination comes in, e.g.
    /// "SitesView". Worked out only when the page shows, not for every link a list builds.
    var name: String {
        guard let page else { return "" }
        var text = Substring(String(describing: page))
        let wrappers = ["ModifiedContent<", "_ConditionalContent<", "Optional<", "Group<"]
        while let wrapper = wrappers.first(where: { text.hasPrefix($0) }) { text = text.dropFirst(wrapper.count) }
        return String(text.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
    }
}

/// Where the viewer is, for the report of a launch that ends on screen (`ErrorReports.screen`): the section, the section
/// opened inside More, and the kind of page pushed on top, e.g. "More > Sources > SitesView". Watchdog kills leave only
/// SwiftUI's frames, which never say which page hung (89fbca661070, 2592843cd275, c4e766ef8d1d). Names only, never what a
/// page shows.
@MainActor enum ScreenTrail {
    private static var section = AppSection.home
    /// The section pushed on More's stack (iPhone, Apple TV). Kept while another tab shows, as More's stack is.
    private static var inMore: String?
    private static var page: String?

    /// Another tab or section. Its top page names itself again as it shows (`page`).
    static func section(_ section: AppSection) {
        self.section = section
        page = nil
        note()
    }

    /// A section's page shows on More's stack, or nil once that stack is back at the More list. Set from the stack's
    /// path, not the list's `onAppear`: at launch the list appears again after a section already pushed on it.
    static func inMore(_ section: AppSection?) {
        inMore = section?.rawValue
        page = nil
        note()
    }

    /// A stack's own first page shows again.
    static func root() {
        page = nil
        note()
    }

    /// A pushed page shows: its kind (`Route.name`).
    static func page(_ name: String) {
        page = name.isEmpty ? "page" : name
        note()
    }

    private static func note() {
        let parts = [section.rawValue, section == .more ? inMore : nil, page]
        ErrorReports.shared.screen(parts.compactMap { $0 }.joined(separator: " > "))
    }
}

/// Drop-in for `NavigationLink(destination:label:)` that pushes through the stack's path.
/// The destination must not wrap itself in a NavigationStack: a stack inside a pushed page drew only a yellow warning
/// sign, and from then on the tab's stack pushed blank pages that bounced back until the app was quit (#3689).
struct RouteLink<Label: View>: View {
    private let route: Route
    private let label: Label
    /// The page opened takes the place of the one the link sits on, instead of stacking on it: chains of pages
    /// that replace each other (Bilibili's related videos, #11408) keep Back one press from where the chain began,
    /// instead of once per video watched. With no swapper in reach, the link pushes as usual.
    private let replaces: Bool
    #if os(macOS)
    @Environment(\.stripDrag) private var drag
    @Environment(\.openRoute) private var openRoute
    #endif
    @Environment(\.swapRoute) private var swapRoute
    #if !os(tvOS)
    @State private var cover = CoverZoom()
    #endif
    init<Destination: View>(replaces: Bool = false, @ViewBuilder destination: @escaping @MainActor () -> Destination, @ViewBuilder label: () -> Label) {
        route = Route(page: Destination.self) { AnyView(destination()) }
        self.replaces = replaces
        self.label = label()
    }
    var body: some View {
        #if os(macOS)
        var route = route
        let _ = route.cover = cover
        if replaces, let swapRoute {
            Button { [route] in if drag?.active != true { swapRoute(route) } } label: { label.environment(\.coverZoom, cover) }
        } else if let drag, let openRoute {
            // In a strip the link under the pointer gets the mouse-up that ends a drag, which must not open it.
            Button { [route] in if !drag.active { openRoute(route) } } label: { label.environment(\.coverZoom, cover) }
        } else {
            NavigationLink(value: route) { label.environment(\.coverZoom, cover) }
        }
        #elseif os(iOS)
        var route = route
        let _ = route.cover = cover
        if replaces, let swapRoute {
            Button { [route] in swapRoute(route) } label: { label.environment(\.coverZoom, cover) }
        } else {
            NavigationLink(value: route) { label.environment(\.coverZoom, cover) }
        }
        #else
        if replaces, let swapRoute {
            Button { swapRoute(route) } label: { label }
        } else {
            NavigationLink(value: route) { label }
        }
        #endif
    }
}

extension EnvironmentValues {
    /// Pushes a page onto the enclosing stack's path. A page opened with `navigationDestination(item:)` is not on the
    /// path, so a `RouteLink` on it pushed underneath it: the new page only showed after Back.
    @Entry var openRoute: RouteOpener? = nil
    /// Swaps the enclosing stack's top page for the pushed one (`RoutePath.swapper`), for links whose page takes
    /// another's place (`RouteLink(replaces:)`). A page opened with `navigationDestination(item:)` is not on the
    /// path, so a swap offered there would take the wrong page's place: with no swapper in reach, such a link
    /// pushes as usual.
    @Entry var swapRoute: RouteOpener? = nil
    /// The pushed page's route (`Route.id`), for a page to find again what it had loaded when it is built anew.
    @Entry var routePage: UUID? = nil
}

/// A tab's stack. Its path is owned by RootView's `SectionPaths`, not by this view's `@State`: `TabView`
/// rebuilds its pages when the tab set changes, which dropped the path on the way back from a video.
private struct RouteStack<Root: View>: View {
    @Environment(Store.self) private var store
    @Bindable var stack: RoutePath
    /// The tab's section, whose pages the assistant opens here (`agentPages`).
    private let section: AppSection
    private let root: Root
    init(section: AppSection, stack: RoutePath, @ViewBuilder root: () -> Root) {
        self.section = section
        self.stack = stack
        self.root = root()
    }
    var body: some View {
        NavigationStack(path: $stack.path) { root.blendingTabBar().keepsTabBar().routeDestinations() }
            .environment(\.openRoute, stack.opener)
            .environment(\.swapRoute, stack.swapper)
            .agentPages(accepts: { [section] in $0 == section }) { stack.path.append($0) }
            // A search for a video shows its results, not a page left pushed on Search's stack (`Store.videoSearches`).
            .onChange(of: store.videoSearches) { if section == .search { stack.path = NavigationPath() } }
    }
}

/// A stack's path, and the one `openRoute` that pushes onto it for the stack's whole life.
@MainActor @Observable final class RoutePath {
    var path = NavigationPath()
    @ObservationIgnored private(set) lazy var opener = RouteOpener { [weak self] in self?.path.append($0) }
    /// Swaps the stack's top page for the one pushed: chains of pages that take each other's place (Bilibili's
    /// related videos, #11408) keep Back one press from where the chain began, instead of once per video watched.
    /// With nothing on the path to take the place of, it pushes as usual.
    @ObservationIgnored private(set) lazy var swapper = RouteOpener { [weak self] in
        guard let self else { return }
        if self.path.isEmpty { self.path.append($0) }
        else { self.path.removeLast(); self.path.append($0) }
    }
}

/// Every section's navigation path, kept in RootView so switching tabs does not throw away the pages left on
/// another tab. `NavigationPath` carries `Route` closures, so this is memory-only: restarting starts at the root.
/// A plain class: only `RoutePath.path` is observed, and looking up a section here never triggers a view update.
@MainActor final class SectionPaths {
    private var stored: [AppSection: RoutePath] = [:]
    #if os(macOS)
    func snapshot(showing section: AppSection, detailPath: NavigationPath) -> MacWindowNavigation.Paths {
        // The active stack only moves into stored when the viewer switches sections.
        var paths = stored.mapValues(\.path)
        paths[section] = detailPath
        return paths
    }

    func restore(_ paths: MacWindowNavigation.Paths, showing section: AppSection) -> NavigationPath {
        for (key, path) in paths { self.path(for: key).path = path }
        return path(for: section).path
    }
    #endif
    func path(for section: AppSection) -> RoutePath {
        if let existing = stored[section] { return existing }
        let path = RoutePath()
        stored[section] = path
        return path
    }
}

#if os(macOS)
/// A window opened alongside another (even a minimized one) starts with its own stacks. Once
/// the last one closes, keep just its paths until a library window reopens (#10792). The video
/// player and the mini player are separate windows and never register here.
@MainActor final class MacWindowNavigation {
    typealias Paths = [AppSection: NavigationPath]
    private let windows = NSHashTable<NSWindow>.weakObjects()
    private var saved: Paths?

    /// Only library windows can host Now Playing or trigger the automatic mini player.
    var libraryWindows: [NSWindow] { windows.allObjects.filter { $0.isVisible || $0.isMiniaturized } }

    fileprivate func opened(_ window: NSWindow) { windows.add(window) }

    fileprivate func closing(_ window: NSWindow, paths: () -> Paths) {
        guard windows.contains(window) else { return }
        windows.remove(window)
        // Switching profiles can rebuild the content of a window AppKit already closed.
        // It has an observer again, but only an open or minimized window keeps its place.
        guard libraryWindows.isEmpty else { return }
        saved = paths()
    }

    func take() -> Paths? {
        defer { saved = nil }
        return saved
    }
}

/// Observe the actual window closing, before SwiftUI tears down its navigation stack.
struct MacWindowCloseObserver: NSViewRepresentable {
    let navigation: MacWindowNavigation
    let paths: () -> MacWindowNavigation.Paths

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.owner = self
        return view
    }
    func updateNSView(_ view: Observer, context: Context) { view.owner = self }

    final class Observer: NSView {
        var owner: MacWindowCloseObserver?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            guard let window else { return }
            owner?.navigation.opened(window)
            center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
        }

        @objc private func closing(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, let owner else { return }
            owner.navigation.closing(window, paths: owner.paths)
        }
    }
}
#endif

/// Pushes a page onto a stack's path (`openRoute`). An object rather than a closure: SwiftUI can't compare closures,
/// so one in the environment was a new value on every update and every pushed page updated with it. On tvOS 27 an
/// alert or sheet over a pushed page then kept the stack updating forever and froze the app (#272).
@MainActor final class RouteOpener {
    private let push: @MainActor (Route) -> Void
    init(_ push: @escaping @MainActor (Route) -> Void) { self.push = push }
    func callAsFunction(_ route: Route) { push(route) }
}

extension View {
    /// Registers `Route` pages; apply once at the root of every NavigationStack.
    func routeDestinations() -> some View {
        #if os(macOS) || os(tvOS)
        modifier(MacRouteDestinations())
        #else
        modifier(PhoneRouteDestinations())
        #endif
    }
}

#if !os(macOS) && !os(tvOS)
/// Pushed pages get `openRoute` on the phone too, as on the Mac and Apple TV: the environment set on the stack
/// reaches its root page, not the pages its destinations build, so a page opened from code found no opener at
/// all. Music's Manage Music Sources is one: with no opener to push with, `SectionOpener` fell back to switching
/// the section, and switching to Sources a second time changed nothing, so the row did nothing (#7710, after
/// #7612).
private struct PhoneRouteDestinations: ViewModifier {
    @Environment(\.openRoute) private var openRoute
    @Environment(\.swapRoute) private var swapRoute
    @Environment(\.coverZoomSpace) private var covers
    @Environment(\.hidesMusicStrip) private var hidesMusicStrip
    func body(content: Content) -> some View {
        content.onAppear { ScreenTrail.root() }.navigationDestination(for: Route.self) { route in
            // `hidesMusicStrip` rides along for the same reason (#7915): Now Playing's stack sets it, and its
            // pushed pages are built here, where the stack's environment does not reach.
            route.build().environment(\.openRoute, openRoute).environment(\.swapRoute, swapRoute).environment(\.hidesMusicStrip, hidesMusicStrip)
                .environment(\.routePage, route.id).assistantPushedPage().blendingTabBar()
                .onAppear { ScreenTrail.page(route.name) }
                .grows(from: route.cover).environment(\.coverZoomSpace, covers)
                // A page swapped for another of its kind (`swapRoute`) is a new page: without this it kept the old one's
                // state, so a related video changed the comments and left the first video playing (#11655).
                .id(route.id)
        }
    }
}
#endif

#if os(macOS) || os(tvOS)
/// Pushed pages get `openRoute` too: the environment set on the detail stack reaches its root page, not the pages its
/// destinations build, so a page opened from code (Discover's search, a person from it) pushed nothing.
private struct MacRouteDestinations: ViewModifier {
    @Environment(\.openRoute) private var openRoute
    @Environment(\.swapRoute) private var swapRoute
    func body(content: Content) -> some View {
        #if os(macOS)
        content.navigationDestination(for: Route.self) { route in
            let _ = route.cover?.prepare(route.id)
            route.build().musicBar().environment(\.openRoute, openRoute).environment(\.swapRoute, swapRoute).environment(\.routePage, route.id).assistantPushedPage()
                .macPage(from: route.cover)
                .id(route.id) // As on the phone: a swapped page starts afresh (#11655).
        }
        #else
        content.onAppear { ScreenTrail.root() }.navigationDestination(for: Route.self) { route in
            route.build().environment(\.openRoute, openRoute).environment(\.swapRoute, swapRoute).environment(\.routePage, route.id)
                .modifier(TVEmptyPageBack()).onAppear { ScreenTrail.page(route.name) }
                .id(route.id) // As on the phone: a swapped page starts afresh (#11655).
        }
        #endif
    }
}
#endif

#if os(macOS)
/// Two fingers swiped right over the detail column go back one page (#1132), the way Safari and Finder
/// do: macOS SwiftUI's `NavigationStack` never turns that scroll into a pop, so the folder pages in
/// Cloud Files (an Emby library among them) could only be left by the toolbar's Back arrow. The events
/// are watched, not taken from the page: a gesture that starts up and down still scrolls, and one over
/// a sideways strip or a text field is still theirs. `SwipeBackTracker` decides when a swipe counts.
private struct MacSwipeBack: NSViewRepresentable {
    var isEnabled: () -> Bool
    var goBack: () -> Void

    // The monitor belongs to the app, not to this view: when SwiftUI took the background view out of its window
    // during navigation, the monitor went with it. The view still marks the area a swipe counts in (the detail
    // column, not the sidebar) and the window it belongs to; it only hands the controller the current page's
    // closures.
    func makeNSView(context: Context) -> AreaView {
        let view = AreaView()
        MacSwipeBackController.shared.update(area: view, isEnabled: isEnabled, goBack: goBack)
        return view
    }

    func updateNSView(_ view: AreaView, context: Context) {
        MacSwipeBackController.shared.update(area: view, isEnabled: isEnabled, goBack: goBack)
    }

    final class AreaView: NSView {
        // The page above takes every click; this view only sizes the area a swipe counts in.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            MacSwipeBackController.shared.remember(self)
        }
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            MacSwipeBackController.shared.remember(self)
        }
    }
}

@MainActor private final class MacSwipeBackController {
    static let shared = MacSwipeBackController()

    private var area: NSView?
    /// The window and the detail column's frame in it, as last seen while the area was in its window. SwiftUI takes
    /// the area out of its window while navigating (#6075); a swipe then still counts only in that window's detail
    /// column, not over the sidebar or in another window that became main (a sign-in page, a plugin window).
    private weak var window: NSWindow?
    private var frame: NSRect = .zero
    private var isEnabled: () -> Bool = { false }
    private var goBack: () -> Void = {}
    private var monitor: Any?
    private var tracker = SwipeBackTracker()

    func update(area: NSView, isEnabled: @escaping () -> Bool, goBack: @escaping () -> Void) {
        self.area = area
        self.isEnabled = isEnabled
        self.goBack = goBack
        guard monitor == nil else { return }
        // Local monitors run on the main thread; the event only passes through, so it need not be Sendable.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            nonisolated(unsafe) let event = event
            let passes = MainActor.assumeIsolated { MacSwipeBackController.shared.passes(event) }
            return passes ? event : nil
        }
    }

    /// Whether the event goes on to the page; a swipe this takes (back, or sideways while it decides) does not.
    private func passes(_ event: NSEvent) -> Bool {
        // SwiftUI takes the background view out of its window while navigating. It is held strongly, and its window
        // and frame are remembered from when it was last in one: a weak area that deallocated there let every later
        // swipe pass through.
        if let area { remember(area) }
        let starts = !event.phase.isDisjoint(with: [.began, .mayBegin])
        // A sheet or the player in its own window is not this stack; a wheel notch is not a swipe;
        // a modifier makes it a zoom or the like, which stays the page's; the sidebar is not the page.
        guard let window, event.window === window, isEnabled(), event.hasPreciseScrollingDeltas,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              frame.contains(event.locationInWindow),
              !belongsToPage(event, in: window)
        else {
            if starts { tracker.reset() }
            return true
        }
        switch tracker.swipe(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                             directionInverted: event.isDirectionInvertedFromDevice,
                             starts: starts, momentum: !event.momentumPhase.isEmpty,
                             tracked: !event.phase.isEmpty || !event.momentumPhase.isEmpty) {
        case .ignore:
            return true
        case .sideways:
            return false
        case .back:
            goBack()
            return false
        }
    }

    /// The area's window and frame, while it is in one. Also when it joins a window or changes size, not only on a
    /// scroll event: a folder opened before any scroll took the area out of its window with nothing remembered, so
    /// every swipe on the page it opened passed through (#6075, from 1.8.52).
    func remember(_ view: NSView) {
        guard view === area, let attached = view.window else { return }
        window = attached
        frame = view.convert(view.bounds, to: nil)
    }

    /// A sideways strip (a row of posters) or a text field under the pointer keeps its own swipe.
    /// The page's own scroll view only scrolls up and down, so it does not count.
    private func belongsToPage(_ event: NSEvent, in window: NSWindow) -> Bool {
        var view = window.contentView?.hitTest(event.locationInWindow)
        while let current = view {
            if current is NSTextField || current is NSTextView { return true }
            if let scroll = current as? NSScrollView, let document = scroll.documentView,
               document.frame.width > scroll.contentView.bounds.width + 1 { return true }
            view = current.superview
        }
        return false
    }
}
#endif

#if os(iOS)
/// The tab bar's accent, fixed for the app's appearance; the pages keep the accent that follows theirs. The glass bar
/// resolved a light-and-dark accent by what was under it, so over Discover's light covers the selected tab took the
/// light appearance's accent, black in Classic, on a dark bar (#3850).
private struct TabBarTint: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let palette = ColorThemes.shared.current.palette
        content.tint(scheme == .dark ? palette.accentDark : palette.accentLight)
    }
}
#endif

#if os(iOS)
/// The iPad's top bar (iOS 18 and later, full width). Given every section, it scrolled sideways (#4116): it starts with the
/// first sections of the sidebar's order that fit, and iPadOS lets the viewer drag others in from the sidebar. Those
/// changes are kept with the order they were made to, so a new order from Edit Tab Bar starts the bar afresh.
enum IPadTopBar {
    static let storageKey = "ipadTopBarCustomization"

    /// How many of `sections`, in order, fit in the top bar of a window this wide. iPadOS 18.2 and 27.2 draw a tab as its
    /// title in 17-point type plus 32 points, and the bar, its sidebar button included, grows to 402 points on windows up
    /// to the 11-inch iPads' portrait width and to 543 on the 13-inch's; past that it scrolls. Wider windows are taken as
    /// the 13-inch's, so they get no more than fit there.
    @MainActor static func slots(_ sections: [AppSection], width: CGFloat) -> Int {
        let room: CGFloat = width < 1000 ? 335 : 475
        let font = UIFont.systemFont(ofSize: UIFontMetrics.default.scaledValue(for: 17), weight: .semibold)
        var used: CGFloat = 0
        for (index, section) in sections.enumerated() {
            used += ceil((section.title as NSString).size(withAttributes: [.font: font]).width) + 32
            if used > room { return max(index, 1) }
        }
        return sections.count
    }

    @available(iOS 18, *)
    private struct Saved: Codable {
        var order: [String]
        var customization: TabViewCustomization
    }

    @available(iOS 18, *)
    static func customization(_ stored: String, order: [String]) -> TabViewCustomization {
        // An order saved while RSS was a section of its own still matches without it: RSS moved into Sources.
        guard let saved = try? JSONDecoder().decode(Saved.self, from: Data(stored.utf8)),
              saved.order.filter({ $0 != AppSection.rss.rawValue }) == order else { return TabViewCustomization() }
        return saved.customization
    }

    @available(iOS 18, *)
    static func stored(_ customization: TabViewCustomization, order: [String]) -> String {
        guard let data = try? JSONEncoder().encode(Saved(order: order, customization: customization)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Which way an iPad's adaptable tab view is showing (#4117).
@MainActor enum AdaptableTabPlacement {
    /// A video page's Full Screen hid the sidebar for as long as it lasts: the viewer still uses the sidebar.
    static var sidebarSteppedAside = false

    /// True for the top bar, false for the sidebar, nil where there's no choice to record: a phone, iOS 17, or a
    /// compact-width window (Split View), where neither is shown.
    static func showsTopBar() -> Bool? {
        guard #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        if sidebarSteppedAside { return false }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let tabs = tabBarController(in: window.rootViewController),
                      tabs.traitCollection.horizontalSizeClass == .regular, tabs.mode != .tabBar else { continue }
                return tabs.sidebar.isHidden
            }
        }
        return nil
    }

    /// Explicitly sets the iPad tab bar controller's sidebar visibility (#10919).
    static func apply(topBar: Bool) {
        guard #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad else { return }
        sidebarSteppedAside = false
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let tabs = tabBarController(in: window.rootViewController),
                      tabs.traitCollection.horizontalSizeClass == .regular, tabs.mode != .tabBar else { continue }
                tabs.sidebar.isHidden = topBar
            }
        }
    }

    private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tabs = controller as? UITabBarController { return tabs }
        for child in controller.children { if let tabs = tabBarController(in: child) { return tabs } }
        return nil
    }
}
#endif

#if os(iOS)
/// Draws a symbol on the tab bar badge whose text is `placeholder`: SwiftUI and UIKit badges take text only, and drop an
/// image in it. The bar can make its badges anew with its tabs, so they are looked for after each change. One it can't
/// find stays a plain red badge.
private struct TabBadgeSymbol: UIViewRepresentable {
    static let placeholder = "\u{2003}"
    let name: String
    /// The tab open now: a change draws the bar's items again.
    let section: AppSection

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) { view.name = name; view.look() }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.clear() }

    final class Anchor: UIView {
        var name = ""
        private var looking: Task<Void, Never>?
        private let drawn = NSHashTable<UIView>.weakObjects()
        override func didMoveToWindow() { super.didMoveToWindow(); look() }
        override func layoutSubviews() { super.layoutSubviews(); look() }

        /// The bar can use the same badge for its next text, such as an update's "New".
        func clear() {
            looking?.cancel()
            drawn.allObjects.forEach { $0.removeFromSuperview() }
        }

        /// The badge comes a moment after the change that shows it.
        func look() {
            looking?.cancel()
            looking = Task { [weak self] in
                for delay in [0, 100, 400, 1_000] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, let bar = Self.tabBar(in: self.window?.rootViewController) else { return }
                    self.draw(in: bar)
                }
            }
        }

        private func draw(in view: UIView) {
            if let label = view as? UILabel, label.text == TabBadgeSymbol.placeholder, let badge = label.superview {
                guard !badge.subviews.contains(where: { $0 is Symbol }) else { return }
                let symbol = Symbol(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)))
                symbol.tintColor = .white
                symbol.contentMode = .center
                symbol.frame = badge.bounds
                symbol.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                badge.addSubview(symbol)
                drawn.add(symbol)
                return
            }
            view.subviews.forEach(draw)
        }

        private static func tabBar(in controller: UIViewController?) -> UITabBar? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs.tabBar }
            for child in controller.children { if let bar = tabBar(in: child) { return bar } }
            return nil
        }
    }

    private final class Symbol: UIImageView {}
}

/// The tab-bar long-press menu is attached to the whole `UITabBar` (#6509, #9361). UIKit's default context-menu
/// preview lifts that view, which blanks the bar's icons while the menu is up and leaves the bar empty until the
/// dismiss animation finishes (#10029). A preview of a separate clear view keeps the live bar in place.
enum TabBarMenuPreview {
    private final class Platter: UIView {}

    @MainActor static func targetedPreview(for bar: UIView) -> UITargetedPreview? {
        guard let window = bar.window, !bar.bounds.isEmpty else { return nil }
        let platter = platter(for: bar, in: window)
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = UIBezierPath()
        let center = bar.convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: window)
        return UITargetedPreview(view: platter, parameters: parameters,
                                 target: UIPreviewTarget(container: window, center: center))
    }

    @MainActor static func removePlatter(from window: UIWindow?) {
        window?.subviews.filter { $0 is Platter }.forEach { $0.removeFromSuperview() }
    }

    @MainActor private static func platter(for bar: UIView, in window: UIWindow) -> UIView {
        let platter = window.subviews.first { $0 is Platter } ?? {
            let view = Platter(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            view.isAccessibilityElement = false
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            window.addSubview(view)
            return view
        }()
        platter.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        platter.center = bar.convert(CGPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: window)
        return platter
    }
}

/// Native context menus on the phone's tab bar (#6509, #9361). UIKit owns the long press and normal tab selection.
/// More keeps its menu of sections kept in More; any other tab with a configured `TabLongPressActions` destination
/// offers that one action. Tabs are told apart by their buttons' places. Their accessibility names are empty until
/// something like VoiceOver asks for them, so going by those, no tab had a menu for most people (#10338, #9998).
private struct TabShortcuts: UIViewRepresentable {
    var actions: TabLongPressActions
    /// The tabs in the bar, in order.
    var tabs: [AppSection]
    var sections: [AppSection]
    var choose: (AppSection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.actions = actions
        coordinator.tabs = tabs
        coordinator.sections = sections
        coordinator.choose = choose
        coordinator.attach(view)
        // SwiftUI may rebuild its controller while applying the tab configuration.
        Task { @MainActor [weak view, weak coordinator] in
            guard let view, let coordinator, view.coordinator === coordinator else { return }
            coordinator.attach(view)
        }
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        view.coordinator = nil
        coordinator.detach()
    }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.attach(self) }
        override func layoutSubviews() { super.layoutSubviews(); coordinator?.attach(self) }
    }

    @MainActor final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var actions = TabLongPressActions()
        var tabs: [AppSection] = []
        var sections: [AppSection] = []
        var choose: ((AppSection) -> Void)?
        private weak var bar: UITabBar?
        private var interaction: UIContextMenuInteraction?

        func attach(_ anchor: UIView) {
            guard let window = anchor.window,
                  let controller = Self.tabController(in: window.rootViewController),
                  controller.tabBar.window === window else {
                detach()
                return
            }
            let target = controller.tabBar
            guard target !== bar else { return }
            detach()
            let menu = UIContextMenuInteraction(delegate: self)
            target.addInteraction(menu)
            bar = target
            interaction = menu
        }

        func detach() {
            TabBarMenuPreview.removePlatter(from: bar?.window)
            if let interaction { bar?.removeInteraction(interaction) }
            interaction = nil
            bar = nil
        }

        private static func tabController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = tabController(in: child) { return tabs }
            }
            return nil
        }

        /// The tab under a press: the bar's buttons from its leading edge are the tabs in their order. A bar drawn small
        /// has one button, the chosen tab's. Any other number of buttons isn't the tabs, and gets no menu.
        private func section(at location: CGPoint, in bar: UITabBar) -> AppSection? {
            guard let window = bar.window, !bar.isHidden, bar.bounds.contains(location),
                  bar.convert(bar.bounds, to: window).midY > window.bounds.midY,
                  let items = bar.items, items.count == tabs.count else { return nil }
            var groups: [[UIControl]] = []
            func collect(_ view: UIView) {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                let buttons = view.subviews.compactMap { $0 as? UIControl }.filter { !$0.isHidden && $0.alpha > 0.01 && !$0.bounds.isEmpty }
                if !buttons.isEmpty { groups.append(buttons) }
                for child in view.subviews where !(child is UIControl) { collect(child) }
            }
            collect(bar)
            func holds(_ button: UIControl) -> Bool { button.convert(button.bounds, to: bar).contains(location) }
            if let row = groups.first(where: { $0.count == tabs.count && $0.contains(where: holds) }) {
                let ordered = row.sorted { $0.convert($0.bounds, to: bar).midX < $1.convert($1.bounds, to: bar).midX }
                guard let place = ordered.firstIndex(where: holds) else { return nil }
                return tabs[bar.effectiveUserInterfaceLayoutDirection == .rightToLeft ? tabs.count - 1 - place : place]
            }
            guard !groups.contains(where: { $0.count == tabs.count }), groups.contains(where: { $0.count == 1 && holds($0[0]) }),
                  let chosen = bar.selectedItem, let place = items.firstIndex(of: chosen) else { return nil }
            return tabs[place]
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard interaction === self.interaction, let bar, let section = section(at: location, in: bar) else {
                return nil
            }
            if section == .more, !sections.isEmpty {
                return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    let actions = self?.sections.map { section in
                        UIAction(title: section.title, image: MenuIcon.uiImage(section.icon)) { [weak self] _ in
                            guard let self, self.bar?.window != nil, self.sections.contains(section) else { return }
                            self.choose?(section)
                        }
                    } ?? []
                    return UIMenu(children: actions)
                }
            }
            let targets = actions.actions(for: section.rawValue)
                .compactMap { AppSection(rawValue: $0) }.filter { $0 != section }
            guard !targets.isEmpty else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return UIMenu(children: []) }
                let menu = targets.map { target in
                    UIAction(title: target.title, image: MenuIcon.uiImage(target.icon)) { [weak self] _ in
                        guard let self, self.bar?.window != nil,
                              self.actions.actions(for: section.rawValue).contains(target.rawValue) else { return }
                        self.choose?(target)
                    }
                }
                return UIMenu(children: menu)
            }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            guard interaction === self.interaction, let bar else { return nil }
            return TabBarMenuPreview.targetedPreview(for: bar)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configuration: UIContextMenuConfiguration,
                                    dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            guard interaction === self.interaction, let bar else { return nil }
            return TabBarMenuPreview.targetedPreview(for: bar)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    willEndFor configuration: UIContextMenuConfiguration,
                                    animator: (any UIContextMenuInteractionAnimating)?) {
            let window = bar?.window
            if let animator {
                animator.addCompletion { TabBarMenuPreview.removePlatter(from: window) }
            } else {
                TabBarMenuPreview.removePlatter(from: window)
            }
        }
    }
}
#endif
