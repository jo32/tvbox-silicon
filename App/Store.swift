import SwiftUI
import TVCore

/// A picked file whose name is already used by a file in the app (#1682): the viewer chooses to replace that copy or
/// to keep both, the new one stored under a free name.
struct ImportConflict: Equatable, Sendable {
    /// The clashing files' stored names, in the order they were picked.
    let names: [String]
    /// The free name each clashing copy takes when both copies are kept.
    let keptNames: [String]
    /// The subscription already using the first clashing file, named as its row shows it; nil when no subscription does.
    let existingTitle: String?
    /// The clashing files picked with a subscription that refers to them by name, which Keep Both can't rename
    /// (`ImportedFiles.Plan.siblingConflicts`). Keep Both is only offered when there are none.
    let siblingNames: [String]
    var canKeepBoth: Bool { siblingNames.isEmpty }
}

/// What importing picked files came to. Cancelled is told apart from failed and from imported, so a page that closes
/// after a successful import stays open when the viewer cancelled the picker or the question about a clashing name.
enum FileImportOutcome: Sendable { case imported, failed, cancelled }

@MainActor @Observable final class Store {
    let searchModel = SearchModel()
    /// Song search and the music player; both outlive the Music page, so a song keeps playing elsewhere in the app.
    /// The Mac and Apple TV list every kind at once, in rows; a phone or iPad starts on songs.
    /// Music extensions the listener imported search alongside the catalogs; with none, they answer nothing at once.
    #if os(macOS) || os(tvOS)
    let musicSearch = MusicSearchModel(catalogs: MusicSearchModel.defaultCatalogs() + [MusicExtensionCatalog(), MusicSpiderCatalog()], kind: .top)
    #else
    let musicSearch = MusicSearchModel(catalogs: MusicSearchModel.defaultCatalogs() + [MusicExtensionCatalog(), MusicSpiderCatalog()])
    #endif
    let music = MusicPlaybackSession()
    /// The Music page's charts, playlists and new albums; fetched when that page first shows.
    /// The music extensions' library groups come after the catalogs' shelves.
    /// The Music page's shelves, one source's at a time (`MusicHomeSource`).
    let musicHomes = MusicHomes()
    let recommendationModel: RecommendationModel
    /// The profile whose library is open (#1456). Everything below that is a `private(set) var` is that profile's, and
    /// `openProfile(_:)` replaces it with another's.
    private(set) var profile: Profile
    private(set) var playbackHistory: PlaybackHistory
    private(set) var playbackDefaults: UserDefaults
    private(set) var pinnedSources: PinnedSources
    /// Watch Now's row order and the sources whose home rows it shows (#3808).
    private(set) var watchNowHomes: WatchNowHomes
    private(set) var watchNowLayout: WatchNowLayout
    /// Kept Watch Now rows and homes on disk (#8845); nil for tests and QA's isolated data.
    private let watchNowAnswers: AnswerCache?
    /// Category chips pinned to the front of their rows, per source, playlist or platform.
    private(set) var pinnedTabs: PinnedTabs
    /// A source's category row in the viewer's order, with the chips they hid (#4157).
    private(set) var tabLayout: TabLayout
    private(set) var hiddenSources: HiddenSources
    /// The viewer's own source types for the recommendation picker (#9092).
    private(set) var sourceKindOverrides: SourceKindOverrides
    /// Sources whose titles stay out of Playback History and Continue Watching only (#4497).
    private(set) var hiddenHistorySources: HiddenHistorySources
    /// Which sources searches ask, apart from hiding (#1552).
    private(set) var searchSources: SearchSources
    /// Live platforms and playlists the viewer turned off (#601, #837).
    private(set) var hiddenLiveSources: HiddenLiveSources
    private(set) var sourceOrder: SourceOrder
    /// The viewer's own source groups (#3670).
    private(set) var sourceFolders: SourceFolders
    /// The viewer's names and notes for sources (#7202), shown in the merged subscription.
    private(set) var sourceAliases: SourceAliases
    /// Each source's own cloud drive order (#7563).
    private(set) var sourceLines: SourceLineRules
    /// Check Sources (#3626): kept here so a check goes on while its page is closed.
    private(set) var sourceCheck: SourceCheck
    /// Check Live Sources (#5985): likewise kept here while its page is closed.
    let liveSourceCheck = LiveSourceCheck()
    /// Keeps the viewer's library the same on their other devices; nil for tests and QA's isolated data. Only the main
    /// profile's library syncs: it is suspended while another profile is open.
    let cloudSync: CloudSync?
    /// The history entry being resumed; another entry, or leaving the page, replaces or cancels it.
    private(set) var resumingHistoryID: String?
    private var resumeTask: Task<Void, Never>?
    /// Every enabled subscription merged in list order, plus configured cloud drives.
    var subscription: Subscription? {
        didSet {
            subscriptionRevision &+= 1
            if oldValue?.lives != subscription?.lives { liveSourceCheck.reset() }
            refreshMusicSpiders()
            // The latest finished source check comes back with the sources it asked (#8332).
            sourceCheck.restore(from: subscription)
        }
    }
    /// Bumps whenever `subscription` changes, so lists worked out from its sources can be kept until then.
    private(set) var subscriptionRevision = 0
    @ObservationIgnored private var keptPageRules: (revision: Int, rules: CatalogClient.PageRules)?
    /// Bumps when a source is marked music or video (`SourceMediaKinds`), for menus and the Sources page.
    private(set) var sourceKindsRevision = 0
    /// The address being typed in to add a subscription.
    var subscriptionAddress: String
    /// What to call the subscription being added; empty shows where it lives instead.
    var subscriptionName = ""
    /// Every subscription the viewer added, in the order they merge.
    var subscriptions: [SubscriptionEntry] = []
    /// The saved list couldn't be decoded at load and its bytes were set aside (`DamagedFile`): an empty list is
    /// not saved (or synced) over it until the viewer adds a subscription again.
    @ObservationIgnored private var subscriptionListWasDamaged = false
    /// Why a subscription last failed to refresh, by address; its last good copy stays in use.
    var subscriptionErrors: [String: String] = [:]
    /// The last good copy of each subscription, by address.
    private(set) var documents: [String: Subscription] = [:]
    /// Bumps when a switched-off subscription's saved copy lands in `documents` after launch, so lists
    /// worked out from those copies (a source group's count) are not kept from before the copy arrived.
    private(set) var documentsRevision = 0
    private(set) var favorites: Favorites
    /// The listener's own playlists (#1568).
    private(set) var playlists: MusicPlaylists
    /// The viewer's own video playlists, played in their order (#6024).
    private(set) var videoPlaylists: VideoPlaylists
    /// Music › Podcasts (#7406): the shows subscribed to and where listening is in each episode. The app's, not a profile's.
    let podcasts: PodcastLibrary
    /// A playlist's name being asked for, at the root of the window (`musicPlaylistPrompts`, #3551).
    var playlistPrompt: MusicPlaylistPrompt?
    /// The series followed from Discover (追剧, #1186).
    private(set) var followedShows: FollowedShows
    /// The movies and series favorited from Discover (#2782, #8574).
    private(set) var followedTitles: FollowedTitles
    var importing = false
    /// Progress of Check Before Importing while probing sources and live playlists (#9594).
    var importCheckProgress: SubscriptionImportCheck.Progress? = nil
    /// Subscriptions the viewer asked to check whose check found failed or unchecked sources or live playlists
    /// (#3216), each waiting for the viewer to choose what to import, in the order their links were added, kept to the
    /// page and the profile that asked. None is dropped while its page is open and its profile stays open.
    let reviews = SubscriptionImportCheck.ReviewSession<PendingImport>()
    /// The pre-import check running now (#3216). Cancelled when its page closes (through the page's task) or the
    /// profile changes; a cancelled check holds and imports nothing.
    @ObservationIgnored private var importCheck: Task<SubscriptionImportCheck.Report, Never>?
    /// How many times another profile was opened since launch (#3216). With the profile's id it says which opening of
    /// a profile an import was asked in, so switching away and back while an import waits still stops it.
    @ObservationIgnored private var profileGeneration = 0
    /// The profile an import asked for now belongs to (#3216); pages read it when the viewer taps Add.
    var importOrigin: SubscriptionImportCheck.Origin { .init(profileID: profile.id, generation: profileGeneration) }
    @ObservationIgnored private var sourceRefresh: Task<Void, Never>?
    /// Switched-off subscriptions' saved copies, read off the launch path (`loadSubscriptions`): nothing on the
    /// first frame merges or shows them, so they decode in the background and land in `documents` when ready.
    /// Switching one on waits for this, so its saved copy is used instead of fetching it again.
    @ObservationIgnored private var deferredCopies: Task<Void, Never>?
    /// The legacy download-progress backfill (`scheduleDownloadProgressBackfill`), once per profile.
    @ObservationIgnored private var downloadBackfill: Task<Void, Never>?
    @ObservationIgnored private var downloadBackfillDoneFor: String?
    var error: String?
    /// Why the last subscription import failed. It shows under the address field, not in the app-wide alert: on
    /// iPhone and iPad that alert closed the Add Subscription sheet over it and took the viewer out of the form (#357).
    var importError: String?
    /// The questions about picked files whose names are already used, while `importSubscriptionFiles` waits for their
    /// answers (#1682). Each one is shown by the page that picked the files (`ImportConflictDialog`), one at a time; a
    /// question whose page goes away is answered Cancel.
    let importConflicts = PromptQueue<ImportConflict, ImportConflictChoice>(fallback: .cancel)
    var notice: String?
    var playing: Channel? {
        // An episode of a listening source (audiobooks, radio, songs) plays in the music player instead (#289).
        didSet {
            // Even selecting the same episode again starts a new playback ownership.
            precacheProgressOwner = nil
            if let channel = playing {
                if let context = channel.historyContext { lineFallback.track(context) } else { lineFallback.reset() }
                if let queue = listeningQueue(for: channel) { playing = nil; listen(queue, from: channel) }
                // A saved episode that is only sound plays there too, from its file (#6585).
                else if let queue = savedListeningQueue(for: channel) { playing = nil; listen(queue, from: channel, streaming: false) }
            } else {
                lineFallback.reset()
                musicVideoQueue = nil
            }
            if let playing { rememberLiveChannel(playing); countRecentLive(playing); loadRoomsAhead(of: playing) }
            // A Watch Together room follows what plays, and is there again when the player closes. Not from a page's
            // onChange: the pages under the room and its player are asleep.
            Task { [weak self] in if let self { WatchTogether.shared.playingChanged(self.playing) } }
        }
    }
    /// Set while a listening source's episode goes to the video player on purpose.
    @ObservationIgnored private var playsAsVideo = false
    /// When each audiobook chapter's source was last asked for a new address (`renewAudiobook`).
    @ObservationIgnored private var audiobookRenewals: [String: Date] = [:]
    /// The channels the live channel playing was picked from, in order (its playlist, or the favorites): the player's
    /// Previous and Next Channel and its channel list go through them (#1010).
    var liveLineup: LiveLineup?
    /// The program guide of the playlist `liveLineup` is (#802).
    private(set) var liveGuide: LiveGuide?
    /// Plays a live channel picked from `lineup`, with its playlist's guide.
    /// `source`: the playlist the list is, whose channel Play Last Channel opens next time (#3985).
    /// `shelf`: the list is the viewer's own (the favorites or the recent channels), not where channels come from.
    /// `lent`: a friend's playlist in a Watch Together room, which isn't where the viewer's channels come from.
    func watch(_ channel: Channel, in lineup: LiveLineup, guide: LiveGuide? = nil, source: LiveSource? = nil, shelf: LiveShelf? = nil, lent: Bool = false) {
        if shelf == nil, !lent { liveBase = LiveBase(lineup: lineup, guide: guide, source: source) }
        #if !os(tvOS)
        // Opened from the favorites or the recent channels, not switched to them in the player: there is no other list to
        // go back to (#10961).
        if shelf != nil, playing == nil { liveBase = nil }
        #endif
        liveShelf = shelf
        liveLineup = lineup
        liveGuide = guide
        liveLineupSource = source?.id
        playing = channel
        refreshLiveLineIndex()
    }
    /// The rest of the playlist for a channel that started before it had loaded, if it still plays and is listed.
    func fillLineup(of channel: Channel, from playlist: LivePlaylist, source: LiveSource) {
        guard playing?.id == channel.id, liveLineupSource == source.id, liveShelf == nil, liveLineup?.channels.count == 1 else { return }
        let lineup = LiveLineup(title: source.name, channels: playlist.channels, isRooms: source.isBuiltIn, more: LiveCatalog.pager(source))
        guard lineup.position(of: channel) != nil else { return }
        let guide = LiveGuide.forPlaylist(source, named: playlist.guide, channels: playlist.channels, in: self)
        liveBase = LiveBase(lineup: lineup, guide: guide, source: source)
        liveLineup = lineup
        liveGuide = guide
        refreshLiveLineIndex()
    }
    /// The viewer's own lists of channels, which the player's channel list always offers beside the playlists (#10109).
    enum LiveShelf: String, CaseIterable, Identifiable {
        case favorites, recents
        var id: String { rawValue }
        var title: String { L10n.text(self == .favorites ? "Favorites" : "Recent Channels") }
        var symbol: String { self == .favorites ? "heart.fill" : "clock.arrow.circlepath" }
    }
    /// Which of them `liveLineup` is.
    private(set) var liveShelf: LiveShelf?
    struct LiveBase { let lineup: LiveLineup, guide: LiveGuide?, source: LiveSource? }
    /// The playlist or the rooms the player opened on. It stays while a favorite or a recent channel plays, so the channel
    /// list still leads back to it.
    private(set) var liveBase: LiveBase?
    /// The channels on a shelf now, whatever platform or playlist they are from.
    func channels(on shelf: LiveShelf) -> [Channel] {
        shelf == .favorites ? favorites.liveChannels : recentLive.map(\.channel)
    }
    /// Plays a channel of a shelf with the rest of it to switch through. The recent channels keep the order they were
    /// picked in while they play, or Next Channel would go back and forth between two.
    func watch(_ channel: Channel, on shelf: LiveShelf) {
        let keeps = shelf == .recents && liveShelf == shelf && playing != nil && liveLineup?.position(of: channel) != nil
        guard !keeps else { playing = channel; return }
        watch(channel, in: LiveLineup(title: shelf.title, channels: channels(on: shelf)), shelf: shelf)
    }
    /// The list the channel plays from, even one of a single channel.
    func openLineup(for channel: Channel) -> LiveLineup? {
        guard channel.replay == nil, let liveLineup, liveLineup.position(of: channel) != nil else { return nil }
        return liveLineup
    }

    /// The channels watched lately (`RecentLiveChannels`), without those of playlists removed or hidden since.
    var recentLive: [LastLiveChannel] {
        _ = recentLiveChanges
        let list = RecentLiveChannels.load(from: Profiles.shared.currentDefaults)
        guard list.contains(where: { !$0.source.isEmpty }) else { return list }
        let sources = Set(liveSources.map(\.id))
        return list.filter { $0.source.isEmpty || sources.contains($0.source) }
    }
    private var recentLiveChanges = 0
    @ObservationIgnored private var recentLiveTask: Task<Void, Never>?
    func removeRecentLive(_ channel: Channel? = nil) {
        let defaults = Profiles.shared.currentDefaults
        RecentLiveChannels.save(channel.map { gone in RecentLiveChannels.load(from: defaults).filter { $0.channel.id != gone.id } } ?? [], to: defaults)
        recentLiveChanges += 1
    }
    /// Counts a live channel as watched once it has played for a moment.
    private func countRecentLive(_ channel: Channel) {
        recentLiveTask?.cancel()
        guard channel.replay == nil, Incognito.remembers, !WatchTogether.shared.isLent(channel), liveLineup?.position(of: channel) != nil || LiveCatalog.isRoomAddress(channel.url) else { return }
        let source = liveShelf == nil && liveLineup?.position(of: channel) != nil ? liveLineupSource ?? "" : ""
        recentLiveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(RecentLiveChannels.settles))
            guard let self, !Task.isCancelled, self.playing?.id == channel.id, Incognito.remembers else { return }
            let defaults = Profiles.shared.currentDefaults
            RecentLiveChannels.save(RecentLiveChannels.adding(LastLiveChannel(source: source, channel: channel), to: RecentLiveChannels.load(from: defaults)), to: defaults)
            self.recentLiveChanges += 1
        }
    }

    /// The playlist `liveLineup` is (`LiveSource.id`); nil for the favorites and a search's list.
    @ObservationIgnored private(set) var liveLineupSource: String?
    /// Keeps a playlist's channel as it starts, and each one switched to in the player, for Play Last Channel (#3985).
    private func rememberLiveChannel(_ channel: Channel) {
        guard let source = liveLineupSource, channel.replay == nil, liveLineup?.position(of: channel) != nil, Incognito.remembers
        else { return }
        LastLiveChannel(source: source, channel: channel).save(to: Profiles.shared.currentDefaults)
    }
    /// Plays a favorite live channel with the other favorite channels to switch through, wherever it was picked: the
    /// Live page, Watch Now or the Favorites page (#1172).
    /// `rooms`: the platform's rooms it was picked among, which the channel list keeps a tap away.
    func watchFavorite(_ channel: Channel, among rooms: LiveLineup? = nil, source: LiveSource? = nil) {
        watch(channel, on: .favorites)
        if let rooms { liveBase = LiveBase(lineup: rooms, guide: nil, source: source) }
    }
    /// The list with its platform's next page of rooms, where it is playing too (#10093); nil when there are no more.
    @discardableResult func loadMoreRooms(in lineup: LiveLineup) async -> LiveLineup? {
        guard let pager = lineup.more else { return nil }
        let fresh = await pager.next(after: lineup.channels)
        guard !fresh.isEmpty else { return nil }
        let longer = lineup.adding(fresh)
        if let base = liveBase, base.lineup.more === pager { liveBase = LiveBase(lineup: longer, guide: base.guide, source: base.source) }
        if liveShelf == nil, liveLineup?.more === pager { liveLineup = longer }
        return longer
    }
    /// Next Channel goes on to the next page rather than back to the first room.
    private func loadRoomsAhead(of channel: Channel) {
        guard liveShelf == nil, let lineup = liveLineup, lineup.more != nil, let at = lineup.position(of: channel), at >= lineup.channels.count - 3 else { return }
        Task { await loadMoreRooms(in: lineup) }
    }
    /// The guide of the list the channel was picked from.
    func guide(for channel: Channel) -> LiveGuide? {
        liveLineup?.channels.contains(where: { $0.id == (channel.replay?.channelID ?? channel.id) }) == true ? liveGuide : nil
    }
    /// The list for the channel panel of a channel that can replay programs (or a replay): even a list of one.
    func replayLineup(for channel: Channel) -> LiveLineup? {
        guard guide(for: channel) != nil, let live = liveChannel(for: channel),
              channel.replay != nil || ProgramCatchup.supports(live) else { return nil }
        return liveLineup
    }
    /// Keeps replay out of channel navigation while allowing an explicit return to its source channel.
    func liveChannel(for channel: Channel) -> Channel? {
        guard let id = channel.replay?.channelID else { return channel }
        return liveLineup?.channels.first { $0.id == id }
    }
    /// Program guide addresses the viewer typed in for live playlists, by playlist address (#802).
    var guideAddresses: [String: String] {
        didSet { if persistsChanges { defaults.set(guideAddresses, forKey: "liveGuideAddresses") } }
    }
    /// The list the channel was picked from, when it holds others to switch to.
    func lineup(for channel: Channel) -> LiveLineup? {
        guard channel.replay == nil, let lineup = liveLineup, lineup.channels.count > 1, lineup.position(of: channel) != nil else { return nil }
        return lineup
    }
    /// The videos whose iPhone watch page is on screen (`PlaybackHistoryContext.id`): their episodes play at the top
    /// of the page instead of in the full-screen player.
    var watchPageScopes: Set<String> = []
    /// A standalone full-screen player cover is already on screen: a watch page appearing underneath it (for example
    /// when folding iPhone Duo from its inner display to its outer display, #1967, #1528, #2103) must not steal
    /// playback from the cover or mount a second player underneath it.
    /// Counted, not a flag: a cover replacing another can appear before the old one disappears (#1967).
    var fullScreenPlayers = 0
    var fullScreenPlayerPresented: Bool { fullScreenPlayers > 0 }
    /// Watch Together's lobby is on screen: it presents the player itself, full screen.
    var watchLobbyPresented = false
    func playsInWatchPage(_ channel: Channel?) -> Bool {
        guard !fullScreenPlayerPresented, !watchLobbyPresented, let scope = channel?.historyContext?.id else { return false }
        return watchPageScopes.contains(scope)
    }
    /// The catalog search sheets on screen, the topmost last: a video picked in one plays in that sheet, so the
    /// sheet presents the player itself. The app's own cover is under the sheet, and a second presentation from
    /// there tears the sheet down (#1618).
    var catalogSearchSheets: [UUID] = []
    var playbackCatalog: PlaybackCatalog?
    /// The Cloud Files folder the playing file came from; its next file plays after it.
    var filesFolder: CloudFilesFolder?
    /// The music video queue currently playing, so Previous/Next and auto-advance step through it (#10945).
    var musicVideoQueue: MusicVideoQueue?
    var resolvingMusicVideo = false
    var resolvingEpisode: Episode?
    var episodeError: String?
    /// Bounded automatic line switching for the playing catalog episode (#2560).
    @ObservationIgnored var lineFallback = PlaybackLineFallback()
    /// Bounded automatic source switching once a source's lines have all failed (#10757).
    @ObservationIgnored var sourceFallback = PlaybackSourceFallback()
    /// When a cached episode's next one may be looked for again (`cacheNext`).
    @ObservationIgnored private var nextCacheAttempts: [String: Date] = [:]
    var autoPlayNext: Bool {
        didSet { if persistsChanges { defaults.set(autoPlayNext, forKey: "autoPlayNextEpisode") } }
    }
    /// When a source's lines have all failed, the same episode is looked for on the other sources and
    /// played from the first that answers (#10757), instead of stopping at the failure screen for the
    /// viewer to change source by hand. Off until turned on (the player's menu; Settings › Playback on
    /// Apple TV, whose player has no such menu): it searches every source.
    var autoSwitchSource: Bool {
        didSet { if persistsChanges { defaults.set(autoSwitchSource, forKey: "autoSwitchSourceOnFailure") } }
    }
    /// While a short episode plays, the next one's first bytes are fetched ahead (`StreamPrecache`), so
    /// switching episodes starts at once. Only what auto-play would play is precached.
    var precacheNext: Bool {
        didSet {
            if !precacheNext { precacheProgressOwner = nil }
            if persistsChanges { defaults.set(precacheNext, forKey: "precacheNextEpisode") }
        }
    }
    /// How much of a single-file link is fetched ahead, in minutes of video (#4166: 100 MB is a minute of one 4K
    /// episode and ten of another); a playlist's first segments come whole either way.
    var precacheMinutes: Int {
        didSet { if persistsChanges { defaults.set(precacheMinutes, forKey: StreamPrecache.minutesKey) } }
    }
    /// A ceiling of the viewer's own on one precached prefix, in megabytes; 0 is none (#4166).
    var precacheCapMegabytes: Int {
        didSet { if persistsChanges { defaults.set(precacheCapMegabytes, forKey: StreamPrecache.capKey) } }
    }
    /// Playback reaches this percentage before the next episode's beginning is fetched, as Senplayer's
    /// precache does: fast-forwards and abandoned episodes pull nothing.
    var precacheProgress: Int {
        didSet { if persistsChanges { defaults.set(precacheProgress, forKey: "precacheNextProgress") } }
    }
    /// The progress percentages the player's menu offers.
    static let precacheProgressOptions = [50, 70, 90]
    /// The episode whose beginning was last fetched ahead, when, and how far the one playing had got then.
    @ObservationIgnored private var precacheTask: Task<Void, Never>?
    @ObservationIgnored private var precacheFor: (episode: Episode, at: Date, position: Double, early: Bool)?
    /// The channel whose next episode can't be fetched ahead: its source asked for a sign-in nobody completed (#9633).
    @ObservationIgnored private var precacheNeedsSignIn: Channel?
    /// UI ownership, independent of the stream URL (the same address can belong to different profiles).
    private struct PrecacheProgressOwner {
        let id: UUID
        let origin: SubscriptionImportCheck.Origin
        let channel: Channel
        let next: Episode
    }
    private var precacheProgressOwner: PrecacheProgressOwner?

    /// The currently playing title's pending next-episode copy, if it was started in this profile opening.
    func precacheProgressID(after channel: Channel) -> UUID? {
        guard let owner = precacheProgressOwner, precacheNext, playing == channel, owner.channel == channel,
              owner.origin == importOrigin, owner.next == nextEpisode(after: channel) else { return nil }
        return owner.id
    }
    private var episodeRequest = UUID()
    private var episodeTask: Task<Void, Never>?
    /// The next episode's stream, resolved while a short episode plays (#1021, #900): Next, the end of the episode and
    /// the queue start it without asking the source again, so the cover no longer waits on the source each time.
    @ObservationIgnored private var nextAhead: (episode: Episode, resolved: Channel, at: Date)?
    @ObservationIgnored private var nextAheadTask: (episode: Episode, task: Task<Void, Never>)?
    /// Signed links expire: one resolved longer ago than this is asked for again. Its precached copy outlives it
    /// (`StreamPrecache.lifetime`): a fresh resolve that gives the same address still starts from the copy.
    static let nextAheadLifetime: TimeInterval = 5 * 60
    /// Episodes this long or shorter (short dramas, clips) have the next one resolved while they play. A longer one's
    /// is resolved 30 seconds before its end for the queue, as before.
    static let nextAheadLength: Double = 10 * 60
    var section: AppSection = .home {
        // Leaving Search spends its way back: opened again from the sidebar or its own tab, it has no page to
        // return to, and its back button clears the words instead of jumping to an old section (#5849).
        didSet {
            if oldValue == .search, section != .search { sectionBeforeSearch = nil }
            if section != oldValue { ScreenTrail.section(section); previousSection = oldValue }
            noteOpenedPage(section)
        }
    }
    /// The section before `section`: where one with no tab opens (`RootView.opensOverPage`).
    @ObservationIgnored private(set) var previousSection: AppSection = .home
    /// The tab Search was opened from (Watch Now's index cards search in place, #3242). Non-nil only while that
    /// search was entered from another tab, so an edge swipe can take the viewer back; cleared once it does.
    var sectionBeforeSearch: AppSection?
    /// Counts video searches started from code (`searchVideos`). Search's stack goes back to its results on each: a
    /// player's Change Source, closed over a title's page on that stack, left the page on screen (#3728).
    private(set) var videoSearches = 0
    /// A page the assistant opened, waiting for its section's stack to push it (App/Agent/Tools/AgentNavigation.swift).
    var agentPage: AgentPageRequest?
    /// A Settings row the assistant opened (`settings_open`): Settings scrolls to it and highlights it, as a search
    /// result does.
    var agentSettingsAnchor: String?
    #if os(macOS)
    /// Only the last library window hands its pages to the next one, within this profile and process.
    @ObservationIgnored private(set) var windowNavigation = MacWindowNavigation()
    /// The Settings category shown in the Mac sidebar (`MacSettingsCategory`), kept as the viewer moves around the app.
    var macSettingsCategory: MacSettingsCategory = .account
    #endif
    /// A section of the Sources page another page sent the viewer to (Music Settings' Music Sources row): Sources scrolls
    /// to `library.<anchor>` and clears it.
    var sourcesAnchor: String?
    /// The page the app opens on, kept per profile; Watch Now when unset (#1673, #2008, #2246).
    /// Stored, so the Settings picker shows a new choice at once (a value read from UserDefaults isn't observed).
    var launchSection: AppSection? {
        didSet {
            // Choosing a page, here or through the assistant, ends opening on the last one.
            if launchSection != nil, launchesOnLastPage { launchesOnLastPage = false }
            // RSS moved into Sources: a launch page set to it (or the assistant setting it) opens on Sources.
            if launchSection == .rss { launchSection = .sites }
            if let value = launchSection { defaults.set(value.rawValue, forKey: "launchSection") }
            else if launchesOnLastPage { defaults.set(LastOpenedPage.value, forKey: "launchSection") }
            else { defaults.removeObject(forKey: "launchSection") }
        }
    }
    /// Whether Launch Page is the page last opened (#10550). `launchSection` is nil then.
    private(set) var launchesOnLastPage = false
    /// The page read as the profile opened, so `openingSection` holds still while the viewer moves about.
    private var openedOnLastPage: AppSection?
    /// What Launch Page asks for now.
    private var chosenLaunchSection: AppSection? { launchesOnLastPage ? openedOnLastPage : launchSection }
    func launchOnLastPage() {
        openedOnLastPage = lastOpenablePage ?? openingSection
        launchesOnLastPage = true
        launchSection = nil
        if let page = openedOnLastPage { LastOpenedPage.remember(page.rawValue, in: defaults) }
    }
    private func loadLaunchSection() {
        launchesOnLastPage = LastOpenedPage.isChosen(defaults)
        openedOnLastPage = LastOpenedPage.page(in: defaults).flatMap(AppSection.init(rawValue:))
        if launchesOnLastPage { lastOpenablePage = openedOnLastPage }
        // While the last page is chosen this reads as nil, and `launchSection` keeps the choice.
        launchSection = Self.savedLaunchSection(defaults.string(forKey: "launchSection"))
    }
    /// The latest section worth coming back to: Settings, where this is chosen, and Search are passed over.
    @ObservationIgnored private var lastOpenablePage: AppSection?
    /// Notes a section the viewer is on, in its tab or inside More.
    func noteOpenedPage(_ page: AppSection) {
        guard AppSection.launchChoices.contains(page) else { return }
        lastOpenablePage = page
        if launchesOnLastPage { LastOpenedPage.remember(page.rawValue, in: defaults) }
    }
    /// The open profile's optional launch recommendation. This is separate from the last source the viewer picked.
    var launchRecommendationSourceID: String? {
        didSet {
            if let id = launchRecommendationSourceID, !id.isEmpty { defaults.set(id, forKey: RecommendationSource.launchKey) }
            else { defaults.removeObject(forKey: RecommendationSource.launchKey) }
        }
    }
    var launchRecommendationChoices: [Site] {
        guard let config = subscription else { return [] }
        return RecommendationSource.launchChoices(sites: recommendationSites(config), origin: config.origin)
    }
    var launchRecommendationSite: Site? {
        guard let id = launchRecommendationSourceID, let config = subscription else { return nil }
        return RecommendationSource.launchSite(id, sites: recommendationSites(config), origin: config.origin)
    }
    /// The existing source picker hands the chosen source back. Recheck its identity and profile because its view can
    /// outlast a subscription update or profile switch while it is on screen.
    func chooseLaunchRecommendation(_ site: Site, origin: URL, owner: SubscriptionImportCheck.Origin) {
        guard importOrigin == owner, let config = subscription else { return }
        let id = RecommendationSource.launchID(site, origin: origin)
        guard RecommendationSource.launchSite(id, sites: recommendationSites(config), origin: config.origin) != nil else { return }
        launchRecommendationSourceID = id
    }
    private func prepareLaunchRecommendation() {
        guard openingSection == .home, launchRecommendationSourceID != nil, let config = subscription else { return }
        RecommendationSource.applyLaunchPreference(to: defaults, sites: recommendationSites(config), origin: config.origin)
    }
    /// A saved launch page: RSS, a section until it moved into Sources, opens on Sources.
    static func savedLaunchSection(_ raw: String?) -> AppSection? {
        let section = AppSection(rawValue: raw ?? "")
        return section == .rss ? .sites : section
    }
    /// Where the app opens: the launch page, unless it is hidden now (Music before extras, Manga or Novels with no
    /// list), which would open on a tab that isn't there.
    var openingSection: AppSection {
        #if os(tvOS)
        // Nor one switched off in Settings › Sidebar: then Watch Now, or the sidebar's first section without it.
        // Holidays joins the sidebar only while one lasts, so it is in `shown` only then (#9639).
        let shown = Festivals.shared.placing(sidebarLayout.shown(hiding: hiddenSections))
        return chosenLaunchSection.flatMap { shown.contains($0) ? $0 : nil } ?? (shown.contains(.home) ? .home : shown.first ?? .settings)
        #else
        // Nor one switched off in Hide or Show Sections (#8740): then the first browsable section still shown —
        // Watch Now, as before, unless it is hidden too — and Settings when every one of them is, as on Apple TV.
        // Holidays chosen as the launch page opens only while a holiday's page is in the tabs; outside one, or with
        // Holiday Page putting it on Watch Now or off, Watch Now opens instead (#9639).
        if let launch = chosenLaunchSection, !hiddenSections.contains(launch), launch != .festival || Festivals.shared.tab != nil { return launch }
        return AppSection.launchChoices.first { !hiddenSections.contains($0) && ($0 != .festival || Festivals.shared.tab != nil) } ?? .settings
        #endif
    }
    #if os(tvOS)
    /// Apple TV's sidebar as arranged in Settings › Sidebar (#5975, #5359, #1633). Stored, so the sidebar follows the
    /// editor at once; kept for the device rather than per profile, as the phone's tab bar is.
    var sidebarLayout = TVSidebarLayout(stored: UserDefaults.standard.string(forKey: TVSidebarLayout.storageKey) ?? "") {
        didSet { UserDefaults.standard.set(sidebarLayout.stored, forKey: TVSidebarLayout.storageKey) }
    }
    #endif
    /// The Mac sidebar folds away while the manga reader fills the window, and comes back when it closes.
    /// macOS 26 floats the sidebar over the page, so it covered the left part of every comic page.
    var hidesSidebar = false
    #if os(macOS)
    /// 小說／漫畫閱讀器的控制列是否顯示；Mac 的音樂列跟著它淡入淡出，不遮住正在閱讀的頁面。
    var readerChromeVisible = true
    #endif
    /// Whether the open profile itself has an enabled subscription with sources or live playlists.
    private var currentProfileUnlocksExtras: Bool {
        subscriptions.contains { $0.enabled && documents[$0.address].map { !$0.sites.isEmpty || !$0.lives.isEmpty } == true }
    }
    /// Whether another profile on this device has a working subscription, updated when subscriptions or profiles
    /// change so `extrasUnlocked` does no disk work inside view bodies (#1853).
    private var otherProfileUnlocksExtras = false
    /// Unlock additional sections once any profile has an enabled subscription with sources or live playlists.
    var extrasUnlocked: Bool {
        currentProfileUnlocksExtras || otherProfileUnlocksExtras
    }
    /// Sections kept out of the tab bar and sidebar until then; Manga while no Venera comic source list
    /// is subscribed (added with Add Subscription, like any other). Music shows once an LX Music source is
    /// added, as Manga and Novels do with theirs: the sources page lets anyone add one, and without the
    /// section there is nowhere to play it from (#7209).
    var automaticHiddenSections: [AppSection] {
        // Cloud Files is part of Sources now: a signed-in drive's tile there opens its files. The section stays so saved
        // tab orders and launch pages still read; it is never listed.
        var hidden: [AppSection] = extrasUnlocked || !lxSources.isEmpty ? [.files] : [.music, .files]
        // Novels/Manga stay findable once extras are unlocked (their welcome pages explain adding a source,
        // #6091), and while the shelf still holds books even if every list was deleted.
        if !extrasUnlocked, MangaStore.shared.repositories.isEmpty, MangaStore.shared.sources.isEmpty,
           MangaStore.shared.favorites.isEmpty, MangaStore.shared.history.isEmpty,
           MangaStore.shared.cloudLibraries.libraries.isEmpty { hidden.append(.manga) }
        if Self.novelsHidden(extrasUnlocked: extrasUnlocked, lists: NovelStore.shared.lists.count,
                             shelf: NovelStore.shared.shelf.count, offers: NovelStore.shared.offers.count) {
            hidden.append(.novels)
        }
        // RSS is managed on the Sources page (Sources › RSS). The phone also lists it in More, once a feed is subscribed
        // (#11196); elsewhere the section stays only so saved values read.
        #if os(iOS)
        if FeedStore.shared.feeds.isEmpty { hidden.append(.rss) }
        #else
        hidden.append(.rss)
        #endif
        return Self.withListeningPages(hidden, audiobooks: hasAudiobooks)
    }
    /// Whether the Audiobooks page has anything to show: an audiobook on the bookshelf (#8044), or an audiobook source
    /// to browse or search from it (#10045, #11219). `hiddenSections` asks this, so it can't ask back whether Novels is hidden.
    var hasAudiobooks: Bool {
        NovelLibrary.shown(NovelStore.shared.shelf).contains(where: \.book.isAudio)
            || !NovelStore.shared.audioExplorable.isEmpty || !NovelStore.shared.audioSearchable.isEmpty
    }
    /// The listening pages go with the section they belong to: Podcasts and Radio with Music, Audiobooks with Novels, and
    /// Audiobooks stays out too while there are none.
    private nonisolated static func withListeningPages(_ hidden: [AppSection], audiobooks: Bool = true) -> [AppSection] {
        var hidden = hidden
        if hidden.contains(.music), !hidden.contains(.podcasts) { hidden.append(.podcasts) }
        if hidden.contains(.music), !hidden.contains(.radio) { hidden.append(.radio) }
        if !audiobooks || hidden.contains(.novels), !hidden.contains(.audiobooks) { hidden.append(.audiobooks) }
        return hidden
    }
    /// Whether Novels is kept out of the tab bar and More. A subscription that only offers book source
    /// lists unlocks no extras (it has no sites or live playlists), and the lists it offers aren't added
    /// yet, so with offers alone the section stayed hidden, however the tab bar was arranged (#6089, #6090).
    /// Offers keep it findable, as a list or a shelf book does.
    nonisolated static func novelsHidden(extrasUnlocked: Bool, lists: Int, shelf: Int, offers: Int) -> Bool {
        !extrasUnlocked && lists == 0 && shelf == 0 && offers == 0
    }
    /// The sections hidden everywhere: the app's own (`automaticHiddenSections`) and the ones the viewer switched
    /// off in Settings › Appearance & Tab Bar › Hide or Show Sections on iOS (#8740). The tab order keeps them,
    /// so one switched back on returns to the place it had.
    var hiddenSections: [AppSection] {
        let automatic = automaticHiddenSections
        return Self.withListeningPages(automatic + userHiddenSections.filter { !automatic.contains($0) })
    }
    /// Where the viewer's own section switches are kept: comma-separated `AppSection` raw values, per device as the
    /// phone's tab order is — a Mac or Apple TV layout is unlike the phone's, and Apple TV has its own in Settings ›
    /// Sidebar. Not backed up, as the tab order isn't.
    static let userHiddenSectionsKey = "hiddenAppSections"
    /// Sections the viewer switched off (#8740). Settings can't be one: without it the page itself is unreachable. Nor can
    /// Holidays, whose switch sets Holiday Page (`Festivals.placement`).
    /// The key is written only on iOS, where the switches are; everywhere else the set stays empty.
    var userHiddenSections: Set<AppSection> = Set((UserDefaults.standard.string(forKey: Store.userHiddenSectionsKey) ?? "")
        .split(separator: ",").compactMap { AppSection(rawValue: String($0)) }).subtracting([.settings, .festival]) {
        didSet {
            let sections = userHiddenSections.subtracting([.settings, .festival])
            UserDefaults.standard.set(sections.map(\.rawValue).sorted().joined(separator: ","), forKey: Self.userHiddenSectionsKey)
        }
    }
    /// Whether Music's library lists Audiobooks: as the section, but for one on the shelf also while Novels is hidden.
    /// A viewer who switched Audiobooks off in Hide or Show Sections doesn't see it revive in Music (#10600).
    var hasAudiobooksPage: Bool {
        guard !userHiddenSections.contains(.audiobooks) else { return false }
        return NovelLibrary.shown(NovelStore.shared.shelf).contains(where: \.book.isAudio)
            || !hiddenSections.contains(.novels)
                && (!NovelStore.shared.audioExplorable.isEmpty || !NovelStore.shared.audioSearchable.isEmpty)
    }
    /// The open profile's defaults: the main defaults for the main profile.
    private var defaults: UserDefaults
    /// The main defaults, which QA's switches are read from.
    private let baseDefaults: UserDefaults
    /// Where the open profile keeps its subscription copies; nil for the main profile's usual place.
    private var profileFolder: URL?
    private let http = HTTPClient()
    /// Rebuilt source rows are expensive (every source is classified and copied) and Watch Now reads
    /// them many times while drawing one frame. The stamp is the inputs, so a later frame reuses the row.
    /// Not observed: views fill these while drawing, and a write would draw every reader again.
    @ObservationIgnored private var siteListStamp = ""
    /// `visibleHistory` and `visibleFavorites` as the last read left them, with what they were worked out from: the pages
    /// read them many times while drawing one frame, and each read walked every history entry against every source.
    /// Not observed, like the rows above: a write here would draw every reader again.
    @ObservationIgnored private var visibleHistoryCache: (stamp: HistoryStamp, entries: [PlaybackHistoryEntry])?
    @ObservationIgnored private var unmergedHistoryCache: (stamp: HistoryStamp, entries: [PlaybackHistoryEntry])?
    @ObservationIgnored private var visibleFavoritesCache: (stamp: FavoritesStamp, items: [FavoriteItem])?
    /// The subscription's sources as `origin|sourceKey`, with the revision they were read at: the history entries and
    /// favorites that name a source are looked up in it, instead of walking every source for each of them.
    @ObservationIgnored private var presentSources: (revision: Int, keys: Set<String>, named: [String: Int])?
    /// What a cached `visibleHistory` was worked out from: only its own inputs. It shared one stamp with
    /// `visibleFavorites`, so a favorite changing rebuilt the history list and — the costly direction — the
    /// position a player saves every few seconds (`PlaybackHistory.record`) rebuilt the favorites list,
    /// walking every favorite against every source, all through a film.
    private struct HistoryStamp: Equatable {
        let history: Int, hidden: Int, historyHidden: Int, subscription: Int, mergesSources: Bool
    }
    /// What a cached `visibleFavorites` was worked out from: the favorites and the subscription that says
    /// which of their sources are here. Nothing of the history's.
    private struct FavoritesStamp: Equatable {
        let favorites: Int, subscription: Int
    }
    @ObservationIgnored private var cloudDrivesObserver: NSObjectProtocol?
    /// AList, WebDAV and Emby servers changed here: iCloud sync uploads them (#2884).
    @ObservationIgnored private var alistServersObserver: NSObjectProtocol?
    /// Changes to music, comic, book and live sources and the comic and book shelves, which iCloud sync uploads.
    @ObservationIgnored private var sourceSyncObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var livePluginsObserver: NSObjectProtocol?
    /// The installed live plugins' platforms, shown in Live TV even without a subscription.
    private(set) var livePluginPlatforms = LivePlugins.shared.platforms
    /// The installed live plugins and the LX Music sources, listed under Settings › Subscriptions with the subscriptions.
    private(set) var livePlugins = LivePlugins.shared.installed
    private(set) var lxSources = LXSourceLibrary.shared.sources
    @ObservationIgnored private var lxSourcesObserver: NSObjectProtocol?
    @ObservationIgnored private var developerServerObserver: NSObjectProtocol?
    /// Every live source, hidden ones too: the subscription's (with the plugins' platforms), or the plugins' alone.
    var allLiveSources: [LiveSource] { subscription?.lives ?? livePluginPlatforms.map(\.source) }
    /// Live TV's sources: the ones the viewer hasn't hidden.
    var liveSources: [LiveSource] { allLiveSources.filter { !hiddenLiveSources.contains($0) } }
    /// The merged subscription's sources as `origin|sourceKey`, for the history entries and favorites that name one;
    /// empty without a subscription.
    private var presentSourceKeys: Set<String> {
        if let cached = presentSources, cached.revision == subscriptionRevision { return cached.keys }
        guard let config = subscription else { return [] }
        let keys = Set(config.sites.map { "\($0.origin(or: config.origin).absoluteString)|\($0.sourceKey)" })
        presentSources = (subscriptionRevision, keys, config.sourcesByKeyAndName)
        return keys
    }
    /// Playback history whose source is not hidden.
    var visibleHistory: [PlaybackHistoryEntry] {
        let stamp = HistoryStamp(history: playbackHistory.revision,
                                 hidden: hiddenSources.revision, historyHidden: hiddenHistorySources.revision,
                                 subscription: subscriptionRevision, mergesSources: mergesHistorySources)
        if let cached = visibleHistoryCache, cached.stamp == stamp { return cached.entries }
        let entries = playbackHistory.visibleEntries(hiding: hiddenSources, excludingHistory: hiddenHistorySources,
                                                     mergingSources: stamp.mergesSources, opens: historyLineOpens)
        visibleHistoryCache = (stamp, entries)
        return entries
    }
    /// `visibleHistory` with every show still under each source it was watched on, for looking at one source (#10816).
    var unmergedHistory: [PlaybackHistoryEntry] {
        guard mergesHistorySources else { return visibleHistory }
        let stamp = HistoryStamp(history: playbackHistory.revision,
                                 hidden: hiddenSources.revision, historyHidden: hiddenHistorySources.revision,
                                 subscription: subscriptionRevision, mergesSources: false)
        if let cached = unmergedHistoryCache, cached.stamp == stamp { return cached.entries }
        let entries = playbackHistory.visibleEntries(hiding: hiddenSources, excludingHistory: hiddenHistorySources,
                                                     opens: historyLineOpens)
        unmergedHistoryCache = (stamp, entries)
        return entries
    }
    /// Whether a history line's source is on this device: a title shows under the address this device's subscription
    /// has, when it is watched under two (#2064), and a show watched on two sources under the one that's here (#5069).
    private var historyLineOpens: (PlaybackHistoryContext) -> Bool {
        let present = presentSourceKeys, named = presentSources?.named ?? [:]
        return { context in
            guard context.sourceKey != CloudFiles.sourceKey else { return true }
            if context.origin.scheme == "tvbox-offline" { return true }
            if present.contains("\(context.origin.absoluteString)|\(context.sourceKey)") { return true }
            // The line can still open when this device has the same source under another address (#9821).
            return named[Subscription.historySource(key: context.sourceKey, name: context.sourceName)] == 1
        }
    }
    /// Bumped when Sources in History's merge switch changes, so the lists read from it are drawn again.
    private(set) var historyMergingRevision = 0
    /// Playback History shows a show watched on several sources as one line (#5069, #6972), kept per profile.
    var mergesHistorySources: Bool {
        get { _ = historyMergingRevision; return HistorySourceMerging.isOn(playbackDefaults) }
        set {
            guard newValue != mergesHistorySources else { return }
            HistorySourceMerging.set(newValue, in: playbackDefaults); historyMergingRevision &+= 1
        }
    }
    /// Removes these history lines, and with each the lines it stood for: the title's copies under other addresses
    /// (`PlaybackHistory.remove`) and, while shows are merged, the other sources' lines folded into it, so none of them
    /// shows in its place. `since` keeps the folded lines watched before then, for Clear Recent History. `folded: false`
    /// leaves the other sources' lines, for a page narrowed to one source.
    func removeHistory(_ ids: Set<String>, since: Date? = nil, folded: Bool = true) {
        guard mergesHistorySources, folded else { playbackHistory.remove(ids); return }
        let lines = playbackHistory.visibleEntries(hiding: hiddenSources, excludingHistory: hiddenHistorySources,
                                                   opens: historyLineOpens)
        playbackHistory.remove(PlaybackHistory.foldedCopies(of: ids, in: lines, since: since))
    }
    /// Takes a title out of Continue Watching and keeps its place (#10676), with the other sources' lines folded into it.
    func leaveContinueWatching(_ entry: PlaybackHistoryEntry) {
        let ids: Set<String> = [entry.id]
        let lines = mergesHistorySources ? playbackHistory.visibleEntries(hiding: hiddenSources, excludingHistory: hiddenHistorySources, opens: historyLineOpens) : []
        withAnimation(ContinuousMotion.rows) { playbackHistory.leaveContinueWatching(PlaybackHistory.foldedCopies(of: ids, in: lines)) }
        DiscoverToast.shared.show(.leftContinueWatching)
    }
    /// Continue Watching: the visible history but titles taken out of it (#10676) or marked watched (#3833), which come
    /// back once played again.
    var continueWatching: [PlaybackHistoryEntry] { WatchNowQueue.continueWatching(visibleHistory) }
    /// Favorites whose source is still in the current subscription, mirroring `visibleHistory`: a favorite from a
    /// disabled subscription is hidden until that subscription is back on, instead of failing at tap time (#2783).
    /// Display-only, so re-enabling restores the titles. Live, music and cloud favorites have no subscription
    /// source to check and pass through.
    var visibleFavorites: [FavoriteItem] {
        let stamp = FavoritesStamp(favorites: favorites.revision, subscription: subscriptionRevision)
        if let cached = visibleFavoritesCache, cached.stamp == stamp { return cached.items }
        // Before a subscription has loaded nothing can be checked: hiding every favorite then flashed "No Favorites Yet".
        guard let subscription else { return favorites.items }
        let present = presentSourceKeys
        let named = presentSources?.named ?? [:]
        let drives = Set(subscription.sites.filter(\.isCloudFiles).map(\.sourceKey))
        // A drive's titles carry the address of whichever subscription came first when they were saved, which another
        // device, or another order here, doesn't have: they are here while the drive is signed in (#10258).
        func opens(_ video: FavoriteVideo) -> Bool {
            if present.contains("\(video.origin.absoluteString)|\(video.sourceKey)") || drives.contains(video.sourceKey) { return true }
            // A title saved under another address of this subscription still opens when key and name name one source
            // here (#2064, #9821), the same rule Continue Watching uses.
            return named[Subscription.historySource(key: video.sourceKey, name: video.sourceName)] == 1
        }
        let items = favorites.items.filter { item in
            switch item {
            case .video(let video): opens(video)
            case .episode(let episode): opens(episode.video)
            default: true
            }
        }
        visibleFavoritesCache = (stamp, items)
        return items
    }
    /// `visibleFavorites`, of one kind.
    func visibleFavorites(_ kind: FavoriteKind) -> [FavoriteItem] { visibleFavorites.filter { $0.kind == kind } }
    /// Favorites `visibleFavorites` hides because their source is off or gone (#10240, #10031): kept, not
    /// deleted, so the Favorites page can still show them under Source Unavailable and search the current
    /// sources by title. Empty before a subscription loads, when nothing is hidden either.
    var unavailableFavorites: [FavoriteItem] {
        let visible = Set(visibleFavorites.map(\.key))
        return favorites.items.filter { !visible.contains($0.key) }
    }
    /// Favorites for the home row. Music favorites live in the music section's Liked Songs (#5825), and favorite
    /// channels in Live TV's Favorite Channels, so neither shows here (#10541).
    /// Of the folder chosen for the row, when one is (#8396).
    var homeFavorites: [FavoriteItem] {
        Favorites.home(visibleFavorites.filter { $0.kind != .music && $0.kind != .live }, folder: favorites.homeFolder)
    }
    /// That row's covers, with the titles favorited in Discover among them (#11881), unless the row shows a folder or
    /// Discover is hidden.
    var homeFavoriteCards: [HomeFavorite] {
        let saved = homeFavorites
        if let folder = favorites.homeFolder, let first = saved.first, folder.keys.contains(first.key) { return saved.map { .saved($0) } }
        guard !hiddenSections.contains(.discover) else { return saved.map { .saved($0) } }
        return HomeFavorite.row(saved, movies: followedTitles.titles, series: followedTitles.series.shows)
    }
    /// Where the row's heading leads: to Discover's own lists when nothing is saved from a source.
    var homeFavoritesSection: AppSection { homeFavorites.isEmpty ? .discover : .favorites }
    /// That row's title: the folder's name while the row shows one.
    var homeFavoritesTitle: String {
        guard let folder = favorites.homeFolder, let first = homeFavorites.first, folder.keys.contains(first.key) else { return L10n.text("Favorites") }
        return folder.name
    }

    /// The kinds that have visible favorites, for the Favorites page's filter chips (#2783).
    var visibleKinds: [FavoriteKind] {
        let present = Set(visibleFavorites.map(\.kind))
        return FavoriteKind.allCases.filter(present.contains)
    }
    /// The live playlists among `sources` by the subscription that lists them (#815).
    func livePlaylistGroups(_ sources: [LiveSource]) -> [LivePlaylistGroup] {
        LivePlaylistGroup.make(sources, subscriptions: subscriptions.filter(\.enabled).compactMap { entry in documents[entry.address].map { (entry, $0) } })
    }
    /// The subscription that is just this playlist, which removing the playlist removes.
    /// Two imported files can list the same URL. From a subscription card, only that subscription can be removed.
    func playlistSubscription(_ source: LiveSource, address: String? = nil) -> SubscriptionEntry? {
        subscriptions.first { entry in
            guard address == nil || entry.address == address, let copy = documents[entry.address] else { return false }
            return copy.isPlaylistOnly && copy.lives.contains { $0.url == source.url }
        }
    }
    @ObservationIgnored private var automaticCache: [Site]?
    @ObservationIgnored private var orderedCache: [Site]?
    @ObservationIgnored private var recommendationCache: [Site]?
    @ObservationIgnored private var groupsCache: [Bool: [SourceGroup]] = [:]
    /// What the cached rows were built from: the merged subscription, which subscriptions are on and what they are
    /// named (renaming one must refresh the source group's title, #2255), and the viewer's pins, hides, and order.
    /// A source rename changes the merged subscription revision but keeps the import date and source count (#8100).
    private func currentSiteListStamp() -> String {
        let entries = subscriptions.map { "\($0.address)=\($0.enabled)=\($0.name)" }.joined(separator: "\n")
        return "\(subscriptionRevision)|\(documentsRevision)|\(entries)|\(pinnedSources.revision)|\(hiddenSources.revision)|\(sourceOrder.revision)|\(sourceFolders.revision)"
    }
    private var persistsChanges: Bool { !Self.isolated(baseDefaults) }
    /// Favorites and playlists of an isolated QA run on the Mac, kept apart: there the main defaults are the person's own
    /// (cfprefsd ignores CFFIXED_USER_HOME), so `-qaMusicLibrary` would otherwise like songs in their real library.
    private static func qaLibraryDefaults(base: UserDefaults) -> UserDefaults? {
        #if DEBUG && os(macOS)
        if isolated(base) { return UserDefaults(suiteName: "com.tvbox.yingxia.qa.library") }
        #endif
        return nil
    }
    /// QA's `-qaIsolatedData` runs, which save nothing of the library.
    private static func isolated(_ defaults: UserDefaults) -> Bool {
        #if DEBUG
        return defaults.bool(forKey: "qaIsolatedData")
        #else
        return false
        #endif
    }
    #if os(tvOS)
    private static let keepsFavoritesInDatabase = false
    #else
    private static let keepsFavoritesInDatabase = true
    #endif
    /// Where a profile's library lives: the main defaults and the shared history for the main profile (QA's isolated
    /// data keeps the player's apart), the profile's own suite and folder for the others. Continue Watching, each
    /// title's skip times and the favorites are rows of the profile's `UserDatabase` (`favorites` is where the favorites
    /// are kept; nil for tests and QA's isolated data, whose favorites stay in their defaults, and on Apple TV: its
    /// database is in Caches, which the system may empty, and favorites can't be fetched again).
    private static func library(for profile: Profile, base: UserDefaults)
        -> (defaults: UserDefaults, playback: UserDefaults, history: PlaybackHistory, folder: URL?, favorites: URL?) {
        if !profile.isMain, let folder = Profiles.shared.folder(for: profile) {
            let defaults = Profiles.shared.defaults(for: profile)
            let database = UserDatabase.url(folder: folder)
            EpisodeSkipSettings.keep(in: database, for: defaults)
            return (defaults, defaults, PlaybackHistory(file: folder.appending(path: "playback-history-v1.json"), database: database, defaults: defaults), folder, keepsFavoritesInDatabase ? database : nil)
        }
        if isolated(base) {
            let player = UserDefaults(suiteName: "com.tvbox.yingxia.qa.player") ?? base
            let database = URL.cachesDirectory.appending(path: "qa-player-UserData.sqlite")
            EpisodeSkipSettings.keep(in: database, for: player)
            return (base, player, PlaybackHistory(file: URL.cachesDirectory.appending(path: "qa-player-history.json"), database: database, defaults: player), nil, nil)
        }
        // Tests' own defaults keep their times in them.
        if base === UserDefaults.standard { EpisodeSkipSettings.keep(in: UserDatabase.mainURL, for: base) }
        return (base, base, .shared, nil, keepsFavoritesInDatabase && base === UserDefaults.standard ? UserDatabase.mainURL : nil)
    }
    init(defaults: UserDefaults = .standard) {
        #if os(macOS)
        if defaults === UserDefaults.standard { Self.adoptPreviousBundleDefaults(defaults) }
        #endif
        baseDefaults = defaults
        watchNowAnswers = Self.isolated(defaults) ? nil : AnswerCache.shared
        recommendationModel = RecommendationModel(answers: watchNowAnswers)
        // Tests and QA's isolated data stay in the main profile.
        let profile = defaults === UserDefaults.standard && !Self.isolated(defaults) ? Profiles.shared.current : Profile.main
        self.profile = profile
        let library = Self.library(for: profile, base: defaults)
        self.defaults = library.defaults
        playbackDefaults = library.playback
        playbackHistory = library.history
        profileFolder = library.folder
        if defaults === UserDefaults.standard && !Self.isolated(defaults) {
            // Comics are each profile's too (#7714, #7700). A comic source's own data is the device's, by its key: it
            // stays while any profile still has the source.
            MangaSources.profileRoots = { Profiles.shared.all.map { Profiles.shared.mangaStorage(for: $0).root } }
            MangaStore.shared.open(Profiles.shared.mangaStorage(for: profile), defaults: library.defaults)
            // The bookshelf likewise (#7599).
            NovelStore.shared.allShelves = { Profiles.shared.all.map { Profiles.shared.novelStorage(for: $0) } }
            NovelStore.shared.open(Profiles.shared.novelStorage(for: profile))
            ColorThemes.shared.open(profile)
            Incognito.shared.open(defaults: library.defaults)
            // Live plugins are each profile's too (#10320).
            Profiles.shared.openLivePlugins(for: profile)
            livePluginPlatforms = LivePlugins.shared.platforms
            livePlugins = LivePlugins.shared.installed
        }
        // A saved launch page beats Watch Now; QA's forced section still overrides it later.
        launchSection = Self.savedLaunchSection(library.defaults.string(forKey: "launchSection"))
        launchesOnLastPage = LastOpenedPage.isChosen(library.defaults)
        let lastPage = LastOpenedPage.page(in: library.defaults).flatMap(AppSection.init(rawValue:))
        openedOnLastPage = lastPage
        lastOpenablePage = lastPage
        launchRecommendationSourceID = library.defaults.string(forKey: RecommendationSource.launchKey)
        sourceCheck = SourceCheck(defaults: library.defaults)
        pinnedSources = PinnedSources(defaults: library.playback)
        watchNowHomes = WatchNowHomes(answers: watchNowAnswers, profile: profile.id)
        watchNowLayout = WatchNowLayout(defaults: library.playback, legacy: defaults, profile: profile.id, answers: watchNowAnswers)
        pinnedTabs = PinnedTabs(defaults: library.playback)
        tabLayout = TabLayout(defaults: library.playback)
        hiddenSources = HiddenSources(defaults: library.playback)
        sourceKindOverrides = SourceKindOverrides(defaults: library.playback)
        hiddenHistorySources = HiddenHistorySources(defaults: library.playback)
        searchSources = SearchSources(defaults: library.playback)
        hiddenLiveSources = HiddenLiveSources(defaults: library.playback)
        #if os(macOS) || os(iOS)
        WebSniff.install(WKWebSniffer())
        CloudflareRelay.install(WKCloudflareSolver())
        #endif
        sourceOrder = SourceOrder(defaults: library.playback)
        sourceFolders = SourceFolders(defaults: library.playback)
        sourceAliases = SourceAliases(defaults: library.playback)
        sourceLines = SourceLineRules(defaults: library.playback)
        cloudSync = defaults === UserDefaults.standard && !Self.isolated(defaults) ? CloudSync() : nil
        podcasts = PodcastLibrary(store: defaults === UserDefaults.standard && !Self.isolated(defaults) ? Self.openPodcastStore() : nil)
        let qaDefaults = Self.qaLibraryDefaults(base: defaults)
        let profileFavorites = Favorites(defaults: qaDefaults ?? library.defaults,
                                         database: qaDefaults == nil ? library.favorites : nil)
        favorites = profileFavorites
        MusicOwnModel.install(profileFavorites)
        playlists = MusicPlaylists(defaults: Self.qaLibraryDefaults(base: defaults) ?? library.defaults)
        videoPlaylists = VideoPlaylists(defaults: Self.qaLibraryDefaults(base: defaults) ?? library.defaults)
        followedShows = FollowedShows(defaults: library.defaults)
        followedTitles = FollowedTitles(defaults: library.defaults)
        autoPlayNext = library.defaults.object(forKey: "autoPlayNextEpisode") == nil || library.defaults.bool(forKey: "autoPlayNextEpisode")
        autoSwitchSource = library.defaults.bool(forKey: "autoSwitchSourceOnFailure")
        precacheNext = library.defaults.object(forKey: "precacheNextEpisode") == nil || library.defaults.bool(forKey: "precacheNextEpisode")
        precacheMinutes = StreamPrecache.minutes(library.defaults)
        precacheCapMegabytes = StreamPrecache.capMegabytes(library.defaults)
        precacheProgress = library.defaults.object(forKey: "precacheNextProgress") == nil ? StreamPrecache.defaultProgress : min(95, max(10, library.defaults.integer(forKey: "precacheNextProgress")))
        guideAddresses = library.defaults.dictionary(forKey: "liveGuideAddresses") as? [String: String] ?? [:]
        subscriptionAddress = ""
        loadSubscriptions(resetting: false)
        // Signing in to a drive or adding a server adds its source; signing out or removing one takes it away.
        cloudDrivesObserver = NotificationCenter.default.addObserver(forName: CloudFiles.drivesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCloudFilesSources() }
        }
        // Installing or removing a live plugin adds or takes away its platform.
        livePluginsObserver = NotificationCenter.default.addObserver(forName: LivePlugins.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.livePluginPlatforms = LivePlugins.shared.platforms
                self.livePlugins = LivePlugins.shared.installed
                self.rebuildSubscription(resetting: false)
            }
        }
        lxSourcesObserver = NotificationCenter.default.addObserver(forName: LXSourceLibrary.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lxSources = LXSourceLibrary.shared.sources }
        }
        // `yingxia serve`: a source developer saved a file, so their subscription loads again (DeveloperServer).
        developerServerObserver = NotificationCenter.default.addObserver(forName: DeveloperServer.changed, object: nil, queue: .main) { [weak self] note in
            guard let origin = note.object as? URL else { return }
            MainActor.assumeIsolated {
                guard let self, let entry = self.subscriptions.first(where: { self.documents[$0.address]?.origin == origin }) else { return }
                Task { await self.refreshSubscription(entry) }
            }
        }
        searchModel.order = sourceOrder
        DownloadLibrary.shared.resolver = { [weak self] item in
            guard let self else { throw CancellationError() }
            return try await self.resolveDownload(item)
        }
        // Songs that were downloading when the app quit carry on, and comic chapters too (#3700). Neither is on
        // the first frame, and first touching either library reads its whole download index (every finished
        // item checked against the disk), so both wait a turn: the downloads resume just after launch instead
        // of holding it up. A page that shows them first still reads the index as it opens, as before.
        Task {
            // The video downloads' index too: touching `DownloadLibrary.shared` above only sets its resolver and
            // removal handler now; the index itself reads here, just after launch, with the other two libraries.
            DownloadLibrary.shared.wake()
            MusicDownloadLibrary.shared.wake()
            #if !os(tvOS)
            // Their failures worded as the comic pages word them.
            ComicDownloadLibrary.shared.describe = { error in
                // Komiic's daily page quota (402), or a site asking to slow down.
                if case .http(let status)? = error as? TVError, status == 402 || status == 429 {
                    return L10n.text("The site limits how many pages can be fetched. Try again later.")
                }
                return error.mangaMessage
            }
            ComicDownloadLibrary.shared.wake()
            #endif
        }
        // Removing a download drops its offline Continue Watching row from the open profile's history; once every
        // stored property is set, as it reads `self`.
        bindDownloadRemoval()
        setUpListening()
        // A liked song keeps the cover and catalogs found for it while it played (#3865).
        music.trackWidened = { [weak self] track in self?.favorites.widen(track) }
        watchSourceAliases()
        if profile.isMain { setUpCloudSync() } else { cloudSync?.isSuspended = true }
        // The launch page (#1673), now that every list that hides a section is read.
        section = openingSection
        prepareLaunchRecommendation()
        // Update on Launch (#3710): opening a profile runs this, but the app's own launch never did,
        // so the setting only took effect after a profile switch. A switch right after launch is a
        // no-op here: both calls guard on `importing`, and `openProfile` refuses the current profile.
        Task { await restoreSubscription(); WatchNowPreload.start(self); await autoUpdateSubscriptions() }
    }
    /// Reads the open profile's subscription list and the saved copy of each, then merges them.
    private func loadSubscriptions(resetting: Bool) {
        // The recommendation source used to be one global pick; give a profile that has never chosen one
        // the value it would have had before profiles, so opening it after an upgrade keeps that pick (#6786).
        // The main profile reads the standard defaults itself, so adopt is a no-op for it.
        RecommendationSource.adopt(from: baseDefaults, into: defaults)
        SubscriptionAutoUpdate.migrate()
        let rawList = defaults.data(forKey: "subscriptions")
        let saved = rawList.flatMap { try? JSONDecoder().decode([SubscriptionEntry].self, from: $0) }
        // A list that is there but can't be decoded is not an empty list: its bytes are set aside beside the
        // copies, and no empty list is saved or synced over it (`saveSubscriptionList`).
        subscriptionListWasDamaged = false
        if let rawList, !rawList.isEmpty, saved == nil {
            subscriptionListWasDamaged = true
            if persistsChanges {
                DamagedFile.preserve(rawList, as: "subscriptions-list", in: (profileFolder ?? Self.subscriptionDirectory).appending(path: "subscriptions"))
            }
            Diagnostics.shared.record(.warning, "subscriptions", "saved list can't be decoded; set aside")
        }
        var entries = saved ?? [], copies: [String: Subscription] = [:]
        // Only an enabled subscription's copy is merged into what the first frame shows, so only those are
        // read here, several at once off the main thread. A switched-off one's copy (a directory adds
        // hundreds, all off) decodes in the background below and joins `documents` when it is ready; the
        // pages that list it are reached later, and switching it on waits for it (`setSubscription`).
        let enabled = entries.filter(\.enabled)
        copies = Self.savedCopies(Dictionary(enabled.map { ($0.address, file(for: $0)) },
                                             uniquingKeysWith: { first, _ in first }),
                                  settingAside: persistsChanges)
        // Builds before several subscriptions kept one, in subscription.json, and before that in defaults. Only
        // when no list was ever saved: a damaged list must not fall through to the legacy address and be replaced.
        let legacyAddress = rawList == nil && profile.isMain ? defaults.string(forKey: "subscriptionAddress") : nil
        let legacyFileData = legacyAddress == nil ? nil : try? Data(contentsOf: Self.legacyFile)
        let legacy = legacyAddress == nil ? nil : legacyFileData ?? defaults.data(forKey: "subscription")
        var legacyWasSetAside = false
        if let legacyAddress {
            entries = [SubscriptionEntry(address: legacyAddress)]
            copies[legacyAddress] = legacy.flatMap { try? JSONDecoder().decode(Subscription.self, from: $0) }
            if let legacy, !legacy.isEmpty, copies[legacyAddress] == nil, persistsChanges {
                // Set aside, not deleted below: the refetch writes a fresh copy, the damaged bytes stay.
                if legacyFileData != nil { legacyWasSetAside = DamagedFile.setAside(Self.legacyFile) != nil }
                else { legacyWasSetAside = DamagedFile.preserve(legacy, as: "subscription-legacy", in: Self.subscriptionDirectory) != nil }
                Diagnostics.shared.record(.warning, "subscriptions", "legacy copy can't be decoded; set aside")
            }
        }
        subscriptions = entries
        documents = copies
        for copy in copies.values { DeveloperServer.shared.follow(copy) }
        subscriptionErrors = [:]
        if persistsChanges, let legacyAddress {
            // The old copy goes only once the new one is saved and reads back as what was
            // migrated: a failed save used to delete the only copy of the subscription, and
            // saving the list first would leave nothing to retry from on the next launch.
            // A legacy copy that does not decode is kept for the same reason — set aside
            // above (`DamagedFile`), which also lets the migration finish instead of
            // setting the same bytes aside at every launch; the address alone is
            // refetched this launch (`restoreSubscription`).
            let copyKept: Bool
            if let legacy, copies[legacyAddress] != nil {
                let destination = file(for: entries[0])
                copyKept = (try? Self.save(legacy, to: destination)) != nil
                    && (try? Data(contentsOf: destination)) == legacy
            } else {
                copyKept = legacyWasSetAside
                    || (legacy == nil
                        && !FileManager.default.fileExists(atPath: Self.legacyFile.path)
                        && defaults.data(forKey: "subscription") == nil)
            }
            if copyKept {
                saveSubscriptionList()
                let listKept = defaults.data(forKey: "subscriptions")
                    .flatMap { try? JSONDecoder().decode([SubscriptionEntry].self, from: $0) }?
                    .map(\.address) == entries.map(\.address)
                if listKept {
                    try? FileManager.default.removeItem(at: Self.legacyFile)
                    defaults.removeObject(forKey: "subscription")
                }
            }
        }
        rebuildSubscription(resetting: resetting)
        deferCopies(entries.filter { !$0.enabled })
    }

    /// One saved subscription copy: nil when the file is gone (tvOS purged Caches) or no longer decodes, which the
    /// launch restore then refetches for an enabled entry. With `settingAside`, one that doesn't decode is set
    /// aside (`DamagedFile`) before that refetch replaces it, so the last bytes of it survive.
    private nonisolated static func savedCopy(at file: URL, settingAside: Bool = false) -> Subscription? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let copy = try? JSONDecoder().decode(Subscription.self, from: data) { return copy }
        if settingAside {
            DamagedFile.setAside(file)
            Diagnostics.shared.record(.warning, "subscriptions", "saved copy can't be decoded; set aside")
        }
        return nil
    }

    /// The saved copies at `files`, by address. Several decode at once on background threads: each is a
    /// whole subscription's JSON, and reading them one after another on the main actor held up launch
    /// (and opening a profile) by the sum of them. One copy reads as it always did, in place.
    private nonisolated static func savedCopies(_ files: [String: URL], settingAside: Bool) -> [String: Subscription] {
        let files = Array(files)
        guard files.count > 1 else {
            guard let file = files.first, let copy = savedCopy(at: file.value, settingAside: settingAside) else { return [:] }
            return [file.key: copy]
        }
        var decoded = [Subscription?](repeating: nil, count: files.count)
        decoded.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer, files = files
            DispatchQueue.concurrentPerform(iterations: files.count) { index in
                buffer[index] = savedCopy(at: files[index].value, settingAside: settingAside)
            }
        }
        var copies: [String: Subscription] = [:]
        for (file, copy) in zip(files, decoded) { if let copy { copies[file.key] = copy } }
        return copies
    }

    /// Reads switched-off subscriptions' saved copies in the background and puts them in `documents`.
    /// A copy lands only while the profile it was read for is still open and the entry is still listed
    /// without a copy, so one fetched, removed or replaced meanwhile is never overwritten by the older read.
    private func deferCopies(_ entries: [SubscriptionEntry]) {
        deferredCopies?.cancel()
        guard !entries.isEmpty else { deferredCopies = nil; return }
        let files = Dictionary(entries.map { ($0.address, file(for: $0)) }, uniquingKeysWith: { first, _ in first })
        let owner = profile.id, generation = profileGeneration, settingAside = persistsChanges
        deferredCopies = Task { [weak self] in
            let copies = await Task.detached(priority: .utility) { Self.savedCopies(files, settingAside: settingAside) }.value
            guard let self, !Task.isCancelled, profile.id == owner, profileGeneration == generation else { return }
            landDeferredCopies(copies)
        }
    }

    /// Puts background-read copies in `documents`, only where the entry is still listed without a copy,
    /// so one fetched, removed or replaced meanwhile is never overwritten by the older read. Landing
    /// bumps `documentsRevision`: a source group counted before the copy arrived must count it after.
    func landDeferredCopies(_ copies: [String: Subscription]) {
        var landed = false
        for (address, copy) in copies
        where documents[address] == nil && subscriptions.contains(where: { $0.address == address }) {
            documents[address] = copy
            DeveloperServer.shared.follow(copy)
            landed = true
        }
        if landed { documentsRevision &+= 1 }
    }

    /// An entry's saved copy, reading its file now when the background read has not landed yet: removing
    /// a subscription and pointing it at another address need what its sources were saved under, and
    /// must not miss it because launch left the copy to decode later.
    private func savedCopy(of entry: SubscriptionEntry) -> Subscription? {
        documents[entry.address] ?? Self.savedCopy(at: file(for: entry))
    }
    // MARK: Profiles (#1456)

    /// Whether this store uses `Profiles.shared` (ordinary app runs, not tests or QA's isolated data).
    private var usesProfiles: Bool { baseDefaults === UserDefaults.standard && !Self.isolated(baseDefaults) }

    /// The download library is shared across profiles; resolve the open profile's history at removal time.
    private func bindDownloadRemoval() {
        DownloadLibrary.shared.onRemove = Self.downloadRemovalHandler { [weak self] in self?.playbackHistory }
    }

    static func downloadRemovalHandler(history: @escaping @MainActor () -> PlaybackHistory?) -> @MainActor ([DownloadItem]) -> Void {
        { removed in
            history()?.removeExact(Set(removed.map { $0.offlineHistoryContext.id }))
        }
    }

    /// Whether another profile can open now: not while a subscription loads into this one, nor in tests or QA's
    /// isolated data.
    var switchesProfiles: Bool { !importing && usesProfiles }

    /// Opens another profile's library in place of this one. What plays stops first, so its place is saved to the
    /// profile it belongs to; RootView is rebuilt for the new profile, so no page of the last one stays on screen.
    func openProfile(_ target: Profile) {
        guard target.id != profile.id, switchesProfiles else { return }
        importConflicts.dismissAll()
        // An import stops with the profile it was asked in, and what its check held waits for no other (#3216).
        profileGeneration += 1
        importCheck?.cancel(); importCheck = nil; importCheckProgress = nil
        if let pending = reviews.queue.current { reviews.dropHeldImports(for: pending.presenter) }
        sourceCheck.stop()
        sourceRefresh?.cancel()
        RefreshFailures.shared.reset()
        liveSourceCheck.reset()
        music.stop()
        // Listening to a book stops too, its place saved to the shelf it was read from (#7599).
        if NovelReadAloud.shared.isActive { NovelReadAloud.shared.stop() }
        playing = nil
        cancelEpisodeSelection(); cancelResume()
        nextAheadTask?.task.cancel(); nextAheadTask = nil; nextAhead = nil
        precacheTask?.cancel(); precacheTask = nil; precacheFor = nil; precacheNeedsSignIn = nil; precacheProgressOwner = nil
        recentLiveTask?.cancel(); liveBase = nil; liveShelf = nil
        liveLineup = nil; liveGuide = nil; playbackCatalog = nil; filesFolder = nil; musicVideoQueue = nil; resolvingMusicVideo = false; watchPageScopes = []; fullScreenPlayers = 0; episodeError = nil
        // The main profile's last changes go up before iCloud stops listening to it.
        if profile.isMain { cloudSync?.flushPending() }
        Profiles.shared.select(target)
        #if os(macOS)
        windowNavigation = MacWindowNavigation()
        #endif
        profile = Profiles.shared.current
        // The theme belongs to the profile (#1594): the new profile's own shows at once.
        ColorThemes.shared.open(profile)
        let library = Self.library(for: profile, base: baseDefaults)
        Incognito.shared.open(defaults: library.defaults)
        // The profile's comics (#7714, #7700), before iCloud listens again below: the main profile's sync must only
        // ever read the main profile's shelf and sources.
        MangaStore.shared.open(Profiles.shared.mangaStorage(for: profile), defaults: library.defaults)
        NovelStore.shared.open(Profiles.shared.novelStorage(for: profile))
        // The profile's own live plugins (#10320), read before the subscription is rebuilt below.
        Profiles.shared.openLivePlugins(for: profile)
        livePluginPlatforms = LivePlugins.shared.platforms
        livePlugins = LivePlugins.shared.installed
        defaults = library.defaults
        playbackDefaults = library.playback
        playbackHistory = library.history
        profileFolder = library.folder
        bindDownloadRemoval()
        sourceCheck = SourceCheck(defaults: library.defaults)
        pinnedSources = PinnedSources(defaults: library.playback)
        watchNowLayout.categoryRows.close()
        watchNowHomes = WatchNowHomes(answers: watchNowAnswers, profile: profile.id)
        watchNowLayout = WatchNowLayout(defaults: library.playback, legacy: baseDefaults, profile: profile.id, answers: watchNowAnswers)
        pinnedTabs = PinnedTabs(defaults: library.playback)
        tabLayout = TabLayout(defaults: library.playback)
        hiddenSources = HiddenSources(defaults: library.playback)
        sourceKindOverrides = SourceKindOverrides(defaults: library.playback)
        hiddenHistorySources = HiddenHistorySources(defaults: library.playback)
        searchSources = SearchSources(defaults: library.playback)
        hiddenLiveSources = HiddenLiveSources(defaults: library.playback)
        sourceOrder = SourceOrder(defaults: library.playback)
        sourceFolders = SourceFolders(defaults: library.playback)
        sourceAliases = SourceAliases(defaults: library.playback)
        sourceLines = SourceLineRules(defaults: library.playback)
        let qaDefaults = Self.qaLibraryDefaults(base: baseDefaults)
        favorites = Favorites(defaults: qaDefaults ?? library.defaults, database: qaDefaults == nil ? library.favorites : nil)
        MusicOwnModel.install(favorites)
        playlists = MusicPlaylists(defaults: Self.qaLibraryDefaults(base: baseDefaults) ?? library.defaults)
        videoPlaylists = VideoPlaylists(defaults: Self.qaLibraryDefaults(base: baseDefaults) ?? library.defaults)
        followedShows = FollowedShows(defaults: library.defaults)
        followedTitles = FollowedTitles(defaults: library.defaults)
        searchModel.order = sourceOrder
        autoPlayNext = library.defaults.object(forKey: "autoPlayNextEpisode") == nil || library.defaults.bool(forKey: "autoPlayNextEpisode")
        autoSwitchSource = library.defaults.bool(forKey: "autoSwitchSourceOnFailure")
        precacheNext = library.defaults.object(forKey: "precacheNextEpisode") == nil || library.defaults.bool(forKey: "precacheNextEpisode")
        precacheMinutes = StreamPrecache.minutes(library.defaults)
        precacheCapMegabytes = StreamPrecache.capMegabytes(library.defaults)
        precacheProgress = library.defaults.object(forKey: "precacheNextProgress") == nil ? StreamPrecache.defaultProgress : min(95, max(10, library.defaults.integer(forKey: "precacheNextProgress")))
        guideAddresses = library.defaults.dictionary(forKey: "liveGuideAddresses") as? [String: String] ?? [:]
        subscriptionAddress = ""; subscriptionName = ""; error = nil; notice = nil; importError = nil
        // The new lists' revisions can match the old ones', so the cached rows go by hand.
        rememberSiteLists("")
        // The same goes for the history and favorites lists, worked out from these instances.
        visibleHistoryCache = nil; unmergedHistoryCache = nil; visibleFavoritesCache = nil; presentSources = nil
        loadSubscriptions(resetting: true)
        loadLaunchSection()
        launchRecommendationSourceID = defaults.string(forKey: RecommendationSource.launchKey)
        section = openingSection
        prepareLaunchRecommendation()
        watchSourceAliases()
        if profile.isMain { setUpCloudSync() }
        cloudSync?.isSuspended = !profile.isMain
        Diagnostics.shared.record(.info, "profile", "opened \(profile.isMain ? "main" : "other") profile")
        Task { await restoreSubscription(); WatchNowPreload.start(self); await autoUpdateSubscriptions() }
    }

    /// Picks up a new name for the open profile.
    func profileRenamed() {
        if let renamed = Profiles.shared.all.first(where: { $0.id == profile.id }), renamed != profile { profile = renamed }
    }

    /// A new profile with a copy of this one's library (#6600): what a backup of the profile holds (subscriptions, favorites,
    /// histories, source choices, comics), the saved subscription copies, so its sources are there at once, and its theme.
    /// It isn't opened. Accounts named after the profile (Komga) stay with the original.
    func duplicateProfile(_ original: Profile) async -> Profile? {
        guard switchesProfiles, Profiles.shared.all.contains(where: { $0.id == original.id }) else { return nil }
        let source = Self.library(for: original, base: baseDefaults)
        let open = original.id == profile.id
        let from = open ? openLibrary : storedLibrary(original)
        let saved = from.snapshot(original, subscriptions: open ? subscriptions : BackupLibrary.savedSubscriptions(source.defaults))
        let comics = MangaStore.shared.backup(of: Profiles.shared.mangaStorage(for: original))
        // The end of a long name goes, not the word that tells the two apart.
        let room = Profiles.maxNameLength - L10n.text("%@ Copy", "").count
        let copy = Profiles.shared.add(named: L10n.text("%@ Copy", String(original.title.prefix(max(1, room)))))
        let target = storedLibrary(copy)
        BackupLibrary.saveSubscriptions(target.restore(saved, subscriptions: [], mode: .replace), to: target.defaults)
        for key in [ColorThemes.key, ColorThemes.customKey] {
            if let value = source.defaults.object(forKey: key) { target.defaults.set(value, forKey: key) }
        }
        if let folder = Profiles.shared.folder(for: copy) {
            let copies = (source.folder ?? Self.subscriptionDirectory).appending(path: "subscriptions")
            let names = saved.subscriptions.map(\.cacheName)
            await Task.detached(priority: .userInitiated) {
                let into = folder.appending(path: "subscriptions")
                try? FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
                for name in names { try? FileManager.default.copyItem(at: copies.appending(path: name), to: into.appending(path: name)) }
            }.value
        }
        NovelStore.shared.copyShelf(from: Profiles.shared.novelStorage(for: original), to: Profiles.shared.novelStorage(for: copy))
        var report = BackupReport()
        await MangaStore.shared.restore(comics, into: Profiles.shared.mangaStorage(for: copy), mode: .replace,
                                        parts: [.comics, .comicSources], report: &report)
        Profiles.shared.livePlugins(for: copy).copy(from: Profiles.shared.livePlugins(for: original))
        refreshOtherProfileExtras()
        return copy
    }

    /// Re-checks whether another profile still unlocks shared sections after one is deleted (#1853).
    func profileRemoved() {
        refreshOtherProfileExtras()
    }

    /// Updates `otherProfileUnlocksExtras` when the open profile itself has no working subscription.
    private func refreshOtherProfileExtras() {
        let unlocked = usesProfiles && !currentProfileUnlocksExtras
            && Profiles.shared.hasWorkingSubscription(besides: profile, mainDirectory: Self.subscriptionDirectory)
        if otherProfileUnlocksExtras != unlocked { otherProfileUnlocksExtras = unlocked }
    }

    /// Removes the app's copy of an imported file, unless another profile lists it too.
    private func removeImportedFile(_ address: String) {
        guard ImportedFiles.isImported(address), !Profiles.shared.lists(address, besides: profile) else { return }
        ImportedFiles.remove(address)
    }

    // MARK: Listening sources (#289)

    /// The music player's queue for an episode of a listening source: the episodes of its line, from it on. Nil for
    /// other sources, for one whose streams turned out to be videos, and when the episode's details aren't at hand.
    private func listeningQueue(for channel: Channel) -> MusicQueue? {
        guard !playsAsVideo, let context = channel.historyContext, let catalog = catalog(for: channel),
              AudioSources.isCandidate(catalog.client.site, origin: catalog.client.origin),
              !AudioSourceVerdicts(defaults: playbackDefaults).showsVideo(context),
              let episode = context.episode(in: catalog.video.episodes) else { return nil }
        return AudioSources.queue(video: catalog.video, from: episode, site: catalog.client.site, origin: catalog.client.origin)
    }

    /// Plays an audiobook's chapters from `index` in the music player (#1130), at `seconds` into that chapter.
    func listen(to book: NovelBook, chapters: [NovelChapter], from index: Int, at seconds: Double?, stream: Channel? = nil) {
        let queue = NovelListening.queue(book: book, chapters: chapters, from: index)
        guard !queue.tracks.isEmpty else { return }
        Diagnostics.shared.record(.info, "music", "audiobook queue=\(queue.tracks.count)")
        music.play(queue, at: seconds.flatMap { $0 > 1 ? $0 : nil }, stream: stream)
        #if os(iOS)
        music.presentsPlayer = true
        #endif
    }

    /// A finished download in Offline Cache that is only sound, in the music player's queue (#6585): an episode of a
    /// listening source (`AudioSources`) or a sound file, with the other saved episodes of its show around it. Each
    /// plays from its file (`resolveListening`). Nil when its source is no longer in the subscription: with no history
    /// entry to keep its place under, it stays in the video player.
    private func savedListeningQueue(for channel: Channel) -> MusicQueue? {
        guard !playsAsVideo, channel.url.scheme == DownloadLibrary.scheme, let context = channel.historyContext,
              !AudioSourceVerdicts(defaults: playbackDefaults).showsVideo(context),
              let id = channel.url.host(), let item = DownloadLibrary.shared.item(id: id), item.status == .completed,
              isListening(item) else { return nil }
        var tracks: [MusicTrack] = [], start = 0
        for saved in DownloadLibrary.shared.completedEpisodes(inShowOf: channel.url) {
            guard let savedContext = saved.id == item.id ? context : saved.historyContext(in: subscription) else { continue }
            if saved.id == item.id { start = tracks.count }
            tracks.append(MusicTrack(source: savedContext, address: saved.source.address))
        }
        guard !tracks.isEmpty else { return nil }
        let first = max(0, min(start - AudioSources.queueLimit / 10, tracks.count - AudioSources.queueLimit))
        return MusicQueue(tracks: Array(tracks[first..<min(tracks.count, first + AudioSources.queueLimit)]), start: start - first)
    }

    /// Sound only: a file of sound (by its extension), or an episode of a source played in the music player.
    private func isListening(_ item: DownloadItem) -> Bool {
        if let media = item.media, AudioSources.soundExtensions.contains((media as NSString).pathExtension.lowercased()) { return true }
        guard let subscription, let site = subscription.sites.first(where: { $0.key == item.source.siteKey }) else { return false }
        return AudioSources.isCandidate(site, origin: site.origin(or: subscription.origin))
    }

    /// The finished download of a source's episode, when it was saved: the music player plays it from there.
    private func savedDownload(for context: PlaybackHistoryContext) -> DownloadItem? {
        DownloadLibrary.shared.loadIfNeeded()
        return DownloadLibrary.shared.items.first {
            $0.status == .completed && $0.source.videoID == context.videoID && $0.source.episodeID == context.episodeID
                && $0.source.flag == context.episodeFlag && $0.historyContext(in: subscription)?.id == context.id
        }
    }

    /// Plays the queue from the channel's stream (or, not `streaming`, each episode from where `resolveListening`
    /// finds it), where this chapter stopped last time.
    private func listen(_ queue: MusicQueue, from channel: Channel, streaming: Bool = true) {
        var position = channel.resumePosition
        if position == nil, let context = channel.historyContext,
           let saved = playbackHistory.entries.first(where: { $0.id == context.id }),
           saved.context.episodeID == context.episodeID, saved.context.episodeFlag == context.episodeFlag, saved.resumePosition > 1 {
            position = saved.resumePosition
        }
        Diagnostics.shared.record(.info, "music", "listening source \(channel.historyContext?.sourceKey ?? "-") queue=\(queue.tracks.count)")
        music.play(queue, at: position, stream: streaming ? channel : nil)
        #if os(iOS)
        // Opened as a video opens its player (Apple TV's `play` does the same). The page the chapter was chosen on
        // has no music strip: the iPhone watch page hides the tab bar that holds it, and an iPad shows it only on
        // Music's pages, so the song played with its controls only in Control Center (#570).
        music.presentsPlayer = true
        #endif
    }

    /// Delete Downloads After Playing (#8140): the downloaded episodes heard to their end go, except the one the player
    /// still holds: it counts as played half a minute before its end, and goes when another plays or the player closes.
    private func deletePlayedEpisodes() {
        guard PodcastLibrary.deleteAfterPlayed else { return }
        let downloads = MusicDownloadLibrary.shared
        let heard = podcasts.playedDownloads(in: downloads.items, playing: music.track?.source?.podcastKey)
        if !heard.isEmpty { downloads.remove(heard) }
    }

    /// At launch, and whenever the player takes another song or closes. The launch call passes
    /// `deletingPlayed: false`: deleting reads the music download index, which launch leaves to the
    /// deferred wake above, and `setUpListening` asks for the deletion a turn later instead.
    private func followPlayedEpisodes(deletingPlayed: Bool = true) {
        withObservationTracking { _ = music.track?.id } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followPlayedEpisodes() }
        }
        if deletingPlayed { deletePlayedEpisodes() }
    }

    /// The music player gets a source's streams from here, saves where a book is in the playback history, and hands
    /// an episode with a picture, or one it can't play, to the video player.
    private func setUpListening() {
        NotificationCenter.default.addObserver(forName: SourceMediaKinds.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sourceKindsRevision += 1
                self.refreshMusicSpiders()
            }
        }
        refreshMusicSpiders()
        podcasts.onPlayed = { [weak self] in self?.deletePlayedEpisodes() }
        followPlayedEpisodes(deletingPlayed: false)
        Task { [weak self] in self?.deletePlayedEpisodes() }
        // A book's intro and outro times are the profile's, as a series' are (#1486).
        music.skipDefaults = { [weak self] in self?.playbackDefaults ?? .standard }
        music.resolveSource = { [weak self] source in
            guard let self else { throw CancellationError() }
            return try await self.resolveListening(source)
        }
        music.recordSource = { [weak self] source, position, duration in
            // A radio station is live: no place to keep, and no history line for it (#9083).
            if source.isRadio { return }
            // A podcast episode's place stays with Podcasts, out of Continue Watching (#7406).
            if let key = source.podcastKey {
                self?.podcasts.record(key, position: position, duration: duration)
                return
            }
            // An audiobook's place goes to the Novels shelf (#1130).
            if let item = NovelListening.item(source) {
                NovelStore.shared.record(item.book, chapter: item.chapter, count: item.count,
                                         position: duration > 0 ? position / duration : 0, seconds: position)
                return
            }
            self?.playbackHistory.record(source.context, position: position, duration: duration)
        }
        music.renewAudiobook = { [weak self] source, position in self?.renewAudiobook(source, at: position) ?? false }
        music.handOffSource = { [weak self] stream, position, picture, covered in
            guard let self, let context = stream.historyContext else { return }
            if picture { AudioSourceVerdicts(defaults: self.playbackDefaults).recordVideo(context) }
            let channel = Channel(name: stream.name, group: stream.group, url: stream.url, logo: stream.logo, headers: stream.headers,
                                  skipScope: stream.skipScope, historyContext: context, resumePosition: position > 1 ? position : nil,
                                  subtitles: stream.subtitles)
            Task { @MainActor [weak self] in
                // The video player can't open while Now Playing is still closing (as PlayOn waits for the player).
                if covered { try? await Task.sleep(for: .milliseconds(700)) }
                guard let self, self.playing == nil else { return }
                self.playsAsVideo = true
                self.playing = channel
                self.playsAsVideo = false
            }
        }
    }

    /// The sources marked music, for the music search, the Music page's shelves and the music channels. Their shelves
    /// are fetched again when the list changes.
    func refreshMusicSpiders() {
        let list = subscription.map { MusicSpiders.marked(in: $0) } ?? []
        let before = MusicSpiders.shared.all.map(\.id)
        MusicSpiders.shared.set(list)
        // Only once the Music page has shown its shelves: at launch they load when the page first opens.
        guard list.map(\.id) != before else { return }
        musicHomes.sourcesChanged(.spider)
    }

    /// Marks a source music or video, or leaves it to its name. Marked music, a stream of it that once had a picture no
    /// longer sends its episodes to the video player.
    func setMediaKind(_ kind: SourceMediaKind, for site: Site, origin: URL) {
        setMediaKind(kind, for: [(site: site, origin: origin)])
    }

    /// The same for several sources at once: one defaults write and one change notice (#9145).
    func setMediaKind(_ kind: SourceMediaKind, for sources: [(site: Site, origin: URL)]) {
        if kind == .music {
            let verdicts = AudioSourceVerdicts(defaults: playbackDefaults)
            for source in sources { verdicts.forget(SourceMediaKinds.id(source.site, origin: source.origin)) }
        }
        SourceMediaKinds.set(kind, for: sources)
    }

    /// An audiobook chapter that didn't play: its source lists the book's chapters again and listening goes on from them
    /// when the chapter has a new address there. Some sources put signed sound addresses, which expire, in the table of
    /// contents, and after the app was closed Continue failed until the book was found again (#1840). Once a chapter in
    /// five minutes, so an address that fails fresh isn't asked for over and over.
    private func renewAudiobook(_ source: MusicSourceEpisode, at position: Double) -> Bool {
        guard let item = NovelListening.item(source) else { return false }
        let key = item.book.id + "#\(item.chapter.index)"
        if let last = audiobookRenewals[key], Date().timeIntervalSince(last) < 300 { return false }
        audiobookRenewals[key] = Date()
        Task { @MainActor [weak self] in
            let chapters = try? await NovelBooks.shared.chapters(item.book, refresh: true)
            guard let self, self.music.queue?.current?.source == source else { return }
            guard let chapters, let index = NovelListening.renewed(item.chapter, in: chapters) else {
                Diagnostics.shared.record(.info, "music", "audiobook source gave no new address")
                self.music.chapterFailed("no new address")
                return
            }
            self.music.play(NovelListening.queue(book: item.book, chapters: chapters, from: index), at: position > 1 ? position : nil)
        }
        return true
    }

    /// A chapter's stream from its source, as Continue Watching gets an episode's.
    private func resolveListening(_ source: MusicSourceEpisode) async throws -> Channel {
        if let item = NovelListening.item(source) { return try await NovelListening.channel(for: item) }
        let context = source.context
        // A radio station plays its live stream, from now (#9083).
        if source.isRadio {
            guard let url = URL(string: source.address) else { throw TVError.invalidConfiguration }
            // No history context: nothing is written to Continue Watching, wherever it plays.
            let station = RadioStations.shared.station(url)
            return Channel(name: context.videoName, group: L10n.text("Radio"), url: url, logo: station?.logo, headers: station?.headers ?? [:])
        }
        // A podcast episode plays its file, from where listening stopped (#7406).
        if let key = source.podcastKey {
            // Downloaded (#8140), it plays from its file, offline too.
            guard let url = MusicDownloadLibrary.shared.episodeFile(key) ?? URL(string: source.address) else { throw TVError.invalidConfiguration }
            return Channel(name: context.displayName, group: context.videoName, url: url, skipScope: context.id, historyContext: context,
                           resumePosition: podcasts.progress[key]?.resumePosition)
        }
        // An episode saved in Offline Cache plays from its file, offline too (#6585).
        if let saved = savedDownload(for: context) {
            let address = try await DownloadLibrary.shared.playbackAddress(for: DownloadLibrary.shared.channel(for: saved).url)
            return Channel(name: context.displayName, group: L10n.text("Offline Cache"), url: address, skipScope: context.id, historyContext: context)
        }
        guard let client = historyClient(PlaybackHistoryEntry(context: context, position: 0, duration: 0, updatedAt: Date())) else {
            throw TVError.unsupported(L10n.text("This history source is no longer in the current subscription. Restore that subscription to continue."))
        }
        let resolved = try await client.playback(source.episode)
        return Channel(name: context.displayName, group: resolved.group, url: resolved.url, logo: resolved.logo,
                       headers: resolved.headers, skipScope: context.id, historyContext: context, subtitles: resolved.subtitles)
    }

    /// Reopen the download’s source with its subscription settings for both episode lists and refreshed media links.
    func downloadClient(for item: DownloadItem) throws -> CatalogClient {
        let config = subscription
        guard let site = config?.sites.first(where: { $0.key == item.source.siteKey })
                ?? CloudSources.current?.sites.first(where: { $0.key == item.source.siteKey }) else {
            throw TVError.unsupported(L10n.text("%@ is no longer in your subscription, so caching can't continue.", item.source.siteName))
        }
        let base = CatalogClient(site: site, origin: config?.origin ?? URL(string: "https://example.invalid/")!, jarURL: config?.spiderURL)
        return config.map { base.applying($0) } ?? base
    }

    private func resolveDownload(_ item: DownloadItem) async throws -> Channel {
        let client = try downloadClient(for: item)
        let plan = try await client.preparePlayback(item.source.episode, forDownload: true)
        let choice = DownloadLibrary.shared.quality(for: item, in: plan) ?? plan.choices[0]
        let channel = try await client.resolvePlayback(plan, choice: choice)
        // A cloud-drive file downloads straight from its CDN, as it plays: through the plugin's
        // proxy every part costs the embedded runtime download threads and interpreted TLS.
        // A file of a drive in Cloud Files downloads from the address its stream reads.
        if channel.url.scheme == CloudStreams.scheme, let media = await CloudStreams.source(for: channel.url) {
            CloudStreams.stop(channel.url)
            return Channel(name: channel.name, group: channel.group, url: media.url, headers: media.headers, subtitles: channel.subtitles)
        }
        // A drive's HLS copy downloads with the headers its CDN wants.
        if let headers = CloudStreams.playlistHeaders(for: channel.url) {
            CloudStreams.stop(channel.url)
            return Channel(name: channel.name, group: channel.group, url: channel.url,
                           headers: channel.headers.merging(headers) { $1 }, subtitles: channel.subtitles)
        }
        let address = try await EmbeddedJarHost.shared.recoverProxy(channel.url)
        if let media = await EmbeddedJarHost.shared.directMedia(address) {
            Diagnostics.shared.record(.info, "download", "cloud direct host=\(media.url.host() ?? "-") length=\(media.length)")
            return Channel(name: channel.name, group: channel.group, url: media.url, headers: media.headers, subtitles: channel.subtitles)
        }
        return address == channel.url ? channel : Channel(name: channel.name, group: channel.group, url: address,
                                                          headers: channel.headers, subtitles: channel.subtitles)
    }
    /// Large subscriptions run to megabytes, past the defaults size limit that aborts tvOS apps,
    /// so each parsed subscription lives in a file. tvOS only offers Caches, which the system may purge;
    /// `restoreSubscription()` refetches what is gone from the saved addresses.
    private static var subscriptionDirectory: URL {
        #if os(tvOS)
        return URL.cachesDirectory
        #else
        return URL.applicationSupportDirectory
        #endif
    }
    private static var legacyFile: URL { subscriptionDirectory.appending(path: "subscription.json") }
    private func file(for entry: SubscriptionEntry) -> URL {
        (profileFolder ?? Self.subscriptionDirectory).appending(path: "subscriptions").appending(path: entry.cacheName)
    }
    private static func save(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
    /// Lets sources on a shared spider borrow classes from the subscription's other plugin archives.
    private static func registerPlugins(_ subscription: Subscription) {
        let archives = subscription.pluginArchives
        Task { await PluginLocator.shared.use(archives) }
    }
    /// Refetches enabled subscriptions whose cached copy is gone.
    func restoreSubscription(limit: Double? = nil, arrived: ((Int) -> Void)? = nil) async {
        let missing = subscriptions.filter { $0.enabled && documents[$0.address] == nil }
        guard !missing.isEmpty, !importing else { return }
        importing = true
        defer { importing = false }
        await fetch(missing, limit: limit, arrived: arrived)
    }
    /// `restoreSubscription` once no import, refresh or restore is running: its guard drops a call made meanwhile, so a
    /// file or subscription an iCloud merge brought while the launch restore still fetched stayed unloaded until the
    /// next launch (#1448). Waits as `autoUpdateSubscriptions` does.
    private func restoreSubscriptionWhenIdle() async {
        var waited = 0
        while importing, waited < 150 {
            try? await Task.sleep(for: .milliseconds(200))
            waited += 1
        }
        await restoreSubscription()
    }
    /// Adds the typed address, or refreshes it when it is already in the list. A directory (多仓)
    /// adds every subscription it lists, switched off, for the viewer to choose from.
    /// `address` is one typed in Settings, or one a link or a file handed over; `name` labels it the way a
    /// typed name does, and stays empty for a file.
    /// `group`: a group of the viewer's own (`SourceFolders`) that every source a subscription brings goes into, as if
    /// each were moved there from its menu. Chosen in Add a Source; ignored for what is not a subscription of sources.
    /// `checkFor`: the page whose viewer asked to check the sources and live playlists first (Check Before Importing,
    /// #3216). A subscription where something failed or could not be checked is held for their pick on that page
    /// (`heldImports`) and nothing of it is imported yet; without it, or with every item verified, the subscription
    /// goes in whole. Cancelling the caller's task (the page closed) or opening another profile stops the check, and
    /// then nothing of the subscription is held or imported.
    /// `origin`: the profile open when the viewer tapped Add (`importOrigin`), bound before anything waits. An import
    /// that no longer belongs to it, because the page closed or another profile opened (even one switched back) while
    /// the address downloaded or the check ran, saves and holds nothing, whatever the address turned out to be.
    func importSubscription(address: String? = nil, name: String? = nil, group: String? = nil, checkFor presenter: UUID? = nil,
                            origin asked: SubscriptionImportCheck.Origin? = nil) async {
        guard !importing else {
            // A refresh, restore or another import is running: say so instead of dropping the import
            // silently, which read as "Confirm does nothing" while the sheet dismissed as if it had
            // worked (#3683).
            importError = L10n.text("Another import or refresh is running. Try again when it finishes.")
            return
        }
        // Bound before the first wait (#3216). A page whose profile is no longer open adds nothing.
        let origin = asked ?? importOrigin
        guard origin == importOrigin, !Task.isCancelled else { return }
        importing = true; importError = nil; notice = nil
        defer { importing = false }
        importError = await importTarget(address: address, name: name, group: group, checkFor: presenter)
    }

    /// The caller owns the import slot until every file has committed or rolled back.
    private func importTarget(address: String?, name: String? = nil, group: String?, checkFor presenter: UUID? = nil) async -> String? {
        let origin = importOrigin
        var typed = (address ?? subscriptionAddress).trimmingCharacters(in: .whitespacesAndNewlines)
        // Legado's one-tap import links (legado://import/bookSource?src=…) carry the list's address.
        if let link = URL(string: typed), let inner = NovelSources.importAddress(link) { typed = inner.absoluteString }
        do {
            // An Apple Podcasts link (pasted alone or in the words its Share button copies) subscribes to the show's own
            // feed, which Apple's directory names, as a pasted feed does. Through `PodcastLibrary.refresh`, so a show
            // whose feed refuses this network still comes in, its episodes from the directory.
            if let appleID = PodcastDirectory.appleID(in: typed) {
                guard let listed = try await PodcastDirectory.feed(appleID: appleID, http: http) else {
                    return L10n.text("This show has no public feed in Apple Podcasts, so it can't be added. Shows that play only in Apple Podcasts, such as subscriber-only shows, can't be followed in other apps.")
                }
                guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                let known = podcasts.isSubscribed(listed.feed)
                let fetched = try await podcasts.refresh(listed.feed, appleID: appleID, http: http)
                guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                podcasts.subscribe(fetched.show, episodes: fetched.episodes)
                notice = known ? L10n.text("You already subscribe to the podcast “%@”.", fetched.show.title)
                    : L10n.text("Subscribed to the podcast “%@”. Listen in Music › Podcasts.", fetched.show.title)
                if address == nil { subscriptionAddress = ""; subscriptionName = "" }
                return nil
            }
            let url = try WebAddress.resolve(typed: typed)
            let staging = presenter == nil ? nil : ImportScript()
            guard let fetched = try await SubscriptionImportCheck.owned(by: origin, current: { importOrigin }, {
                try await http.subscriptionImport(url, fresh: true, staging: staging)
            }) else { throw CancellationError() }
            switch fetched {
            case .subscription(let value):
                let title = (address == nil ? subscriptionName : (name ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                // Only when the viewer asked for it, check the sources and live playlists first (#3216). With anything
                // failed or not checked, the subscription waits for their pick in the review sheet of the page that
                // asked; nothing is left out on their behalf.
                var selected = value
                if let presenter, let staging {
                    // No check starts for a page that closed or a profile that changed (also guarded just above).
                    guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                    let timeout = Duration.seconds(SourceCheckDeadline.current)
                    let total = value.sites.count + value.lives.count
                    importCheckProgress = total > 0 ? SubscriptionImportCheck.Progress(checked: 0, total: total) : nil
                    defer { importCheckProgress = nil }
                    let run = Task {
                        await staging.probe {
                            await SubscriptionImportCheck.inspect(
                                value, siteProbe: SubscriptionImportCheck.siteProbe(value, timeout: timeout),
                                liveProbe: SubscriptionImportCheck.liveProbe(),
                                onProgress: { [weak self] progress in
                                    Task { @MainActor [weak self] in
                                        // Each count hops here on its own, so an older one can arrive late.
                                        guard let self, self.importCheck != nil, self.importOrigin == origin,
                                              let shown = self.importCheckProgress, progress.checked > shown.checked else { return }
                                        self.importCheckProgress = progress
                                    }
                                })
                        }
                    }
                    importCheck = run
                    let checked = await SubscriptionImportCheck.owned(by: origin, current: { importOrigin }, {
                        await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
                    })
                    if importCheck == run { importCheck = nil }
                    importCheckProgress = nil
                    // The page closed or the profile changed while the check ran: nothing of it is held or imported.
                    guard let report = checked, !run.isCancelled else { throw CancellationError() }
                    if report.needsReview {
                        let pending = PendingImport(value: value, report: report, title: title, address: url.absoluteString,
                                                    group: group, presenter: presenter, origin: origin)
                        let choice = await reviews.review(pending)
                        guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                        guard let picked = SubscriptionImportCheck.selected(value, report: report, choice: choice) else { return nil }
                        selected = picked
                    }
                    await staging.accept()
                    guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                }
                keepImported(selected, title: title, url: url, group: group)
            case .directory(let entries):
                let added = entries.filter { entry in !subscriptions.contains { $0.address == entry.address } }
                subscriptions += added
                // Entries this directory added before they were marked with it (#11775) take the mark
                // now, so adding the same address again makes the old batch clearable together.
                for entry in entries {
                    if let index = subscriptions.firstIndex(where: { $0.address == entry.address }),
                       subscriptions[index].directory == nil {
                        subscriptions[index].directory = entry.directory
                    }
                }
                notice = L10n.text("This address lists %lld subscriptions. They were added switched off; turn on the ones you want.", entries.count)
            case .radioPlaylist(let stations):
                // Kept with Music › Radio, which refreshes it; the address as typed, since a redirect may move.
                let title = (address == nil ? subscriptionName : (name ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                RadioStations.shared.keep(stations, from: url, name: title)
                notice = L10n.text("Added a radio playlist (%lld stations). Listen in Music › Radio.", stations.count)
            case .comicSources(let count):
                // Comic source lists feed Manga (and show it); they are listed under Subscriptions too.
                // The name typed for it is kept, as a book source list's is (#3501).
                let title = (address == nil ? subscriptionName : (name ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                MangaStore.shared.addRepository(url, name: title)
                notice = L10n.text("Added a Venera comic source list (%lld sources). Choose the ones to install in Comic Sources.", count)
            case .novelSources(let count, let data):
                // Book source lists feed Novels (and show it); they are listed under Subscriptions too.
                let title = (address == nil ? subscriptionName : (name ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                try NovelStore.shared.addList(url, data: data, name: title)
                notice = L10n.text("Added a Legado book source list (%lld sources). Search and read in Novels.", count)
            case .novelIndex(let offers):
                // A page of lists (or a Legado subscription source that opens one): Book Sources offers them one by one.
                NovelStore.shared.offer(offers)
                notice = L10n.text("This page lists %lld Legado book source lists. Choose the ones to add in Settings › Novels › Book Sources.", offers.count)
            case .lxMusicSource(let script):
                // An LX Music source plays music, so it joins Music's own sources (#1177). A file's copy has no address
                // to fetch it again from.
                let added = Set(LXSourceLibrary.shared.sources.map(\.id))
                guard !Task.isCancelled, origin == importOrigin else { throw CancellationError() }
                let source = try await LXSourceLibrary.shared.add(script: script, origin: ImportedFiles.isImported(url.absoluteString) ? nil : url)
                notice = added.contains(source.id) ? L10n.text("“%@” is already added.", source.info.name)
                    : L10n.text("Added the LX Music source “%@”. Music plays songs through it; manage it in Sources › Music.", source.info.name)
            case .alist(let servers):
                // AList servers are browsed in Cloud Files, not merged as sources.
                let saved = try AListServers.add(servers)
                notice = saved.count == 1 ? L10n.text("Added the AList server %@. Browse it in Cloud Files.", saved[0].name)
                    : L10n.text("Added %lld AList servers. Browse them in Cloud Files.", saved.count)
            case .feed(let address, let document) where PodcastFeed.isPodcast(document):
                // A feed of sound files is a podcast: it goes to Music › Podcasts, not RSS (#7406).
                let episodes = PodcastFeed.episodes(document, feed: address)
                let show = PodcastFeed.show(document, feed: address, episodes: episodes)
                let known = podcasts.isSubscribed(address)
                podcasts.subscribe(show, episodes: episodes)
                if known { Task { try? await podcasts.refresh(address) } }
                notice = known ? L10n.text("You already subscribe to the podcast “%@”.", show.title)
                    : L10n.text("Subscribed to the podcast “%@”. Listen in Music › Podcasts.", show.title)
            case .feed(let address, let document):
                // An RSS/Atom feed feeds the RSS section (#6035); adding it again refreshes it.
                let known = FeedLibrary.shared.subscription(address) != nil
                let feed = FeedLibrary.shared.add(address, document: document)
                notice = known ? L10n.text("“%@” is already added; its articles were refreshed.", feed.title)
                    : L10n.text("Added the RSS feed “%@” (%lld articles). Read it in RSS.", feed.title, document.items.count)
            case .feedList(let outlines):
                // An OPML list adds every feed it names at once (#6035); their articles arrive on
                // each feed's first refresh, so importing a directory fetches nothing more.
                // Outlines marked `type="podcast"` go to Music › Podcasts instead.
                let (added, podcastCount) = importFeedList(outlines)
                if podcastCount == 0 {
                    notice = added == outlines.count
                        ? L10n.text("Added %lld RSS feeds from this list. Read them in RSS.", added)
                        : L10n.text("Added %lld RSS feeds from this list; %lld were already added. Read them in RSS.",
                                    added, outlines.count - added)
                } else {
                    notice = added == outlines.count
                        ? L10n.text("Added %lld feeds from this list.", added)
                        : L10n.text("Added %lld feeds from this list; %lld were already added.",
                                    added, outlines.count - added)
                }
            }
            if address == nil { subscriptionAddress = ""; subscriptionName = "" }
            saveSubscriptionList()
            rebuildSubscription()
            return nil
        } catch {
            // A picked file's copy: its kind, which the error alone doesn't tell.
            let file = ImportedFiles.shape(of: typed).map { " " + $0 } ?? ""
            Diagnostics.shared.failure("subscription", "import host=\((try? WebAddress.resolve(typed: typed))?.host() ?? "-")\(file)", error)
            if error is DecodingError, ImportedFiles.isScriptCopy(typed) {
                return L10n.text("Import failed: %@", L10n.text("This script can't be added on its own. Add the subscription it belongs to, or pick the subscription's JSON file together with its scripts."))
            }
            return L10n.text("Import failed: %@", error.localizedDescription)
        }
    }
    /// Adds a subscription, or one spider script, from a file the viewer picked. The file is copied
    /// into the app (see `ImportedFiles`) and then added like an address.
    @discardableResult
    func importSubscriptionFile(_ file: URL, presenter: UUID) async -> FileImportOutcome {
        await importSubscriptionFiles([file], presenter: presenter)
    }

    /// Keeps an imported subscription (#3216): adds or turns on its entry, files it into `group`, remembers its address
    /// and says how many sources and live playlists came in.
    private func keepImported(_ value: Subscription, title: String, url: URL, group: String?) {
        let entry = SubscriptionEntry.newlyAdded(address: url.absoluteString, name: title)
        // What was already there, read before anything changes (#11819): re-adding the same address
        // refreshes that entry, and another address on the same host joins beside the ones already
        // there. Neither was said out loud, so both read as a silent replacement.
        let refreshed = subscriptions.first(where: { $0.address == entry.address })?.title
        let sameHost = entry.sameHostEntries(in: subscriptions)
        if let index = subscriptions.firstIndex(where: { $0.address == entry.address }) {
            subscriptions[index].enabled = true
            if !title.isEmpty { subscriptions[index].name = title }
        } else { subscriptions.append(entry) }
        keep(value, for: entry)
        if let group { sourceFolders.move(value.sites, origin: value.origin, to: group) }
        if persistsChanges { defaults.set(url.absoluteString, forKey: "subscriptionAddress") }
        var result = L10n.text("Imported sources: %lld · Live playlists: %lld", value.sites.count, value.lives.count)
        if let refreshed {
            result += " " + L10n.text("“%@” was already added; it was refreshed instead of adding a second copy.", refreshed)
        } else if sameHost.count == 1 {
            result += " " + L10n.text("Added as a new subscription; “%@” on the same host was kept.", sameHost[0].title)
        } else if sameHost.count > 1 {
            result += " " + L10n.text("Added as a new subscription; %lld subscriptions on the same host were kept.", sameHost.count)
        }
        notice = result
    }

    /// The held subscription `presenter`'s review shows now, if any (#3216).
    func pendingImport(for presenter: UUID) -> PendingImport? { reviews.queue.current(for: presenter) }

    /// The file picker's answer. When the picker could not hand the files over, it says why instead of doing nothing
    /// (#3683: the picked script was ticked, Open closed the picker, and nothing was added or shown).
    /// `presenter` is the page that picked the files, which shows any question about a clashing name.
    @discardableResult
    func importSubscriptionFiles(_ result: Result<[URL], Error>, group: String? = nil, presenter: UUID) async -> FileImportOutcome {
        switch result {
        case .success(let files) where !files.isEmpty: return await importSubscriptionFiles(files, group: group, presenter: presenter)
        case .success:
            importError = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            return .failed
        case .failure(let error as CocoaError) where error.code == .userCancelled: return .cancelled
        case .failure(let error):
            Diagnostics.shared.failure("subscription", "file picker", error)
            importError = L10n.text("Import failed: %@", error.localizedDescription)
            return .failed
        }
    }

    /// Adds subscriptions from files the viewer picked, taking every file into the app first (#2902): a JSON that
    /// references a sibling script (a bare `api` like `视频1.js`) only works when that script sits next to it in
    /// `ImportedFiles`, and the old single-file picker never copied it. Every picked file that is not a script
    /// is imported as a subscription (#10799); scripts picked alongside one are supporting files, not spiders of their own.
    /// Scripts picked on their own each import as a spider, one after another (#4408: only the first one was added);
    /// one that fails names its file and the rest still go in. Files that add nothing leave no copy behind, and a copy
    /// they replaced comes back (#1682). Returns cancelled when the viewer cancels the question about a clashing name.
    @discardableResult
    func importSubscriptionFiles(_ files: [URL], group: String? = nil, presenter: UUID, allowBooks: Bool = true) async -> FileImportOutcome {
        guard !files.isEmpty else { return .cancelled }
        let others = usesProfiles ? Profiles.shared.subscriptionAddresses(besides: profile) : []
        guard let pick = await ImportedFiles.resolve(files, allowBooks: allowBooks, own: subscriptions.map(\.address), others: others, ask: { plan in
            await askImportConflict(plan, presenter: presenter)
        }) else { return .cancelled }
        let (books, rest, plan, choice) = pick
        // Keep Both would rename a file the subscription refers to by name: refused before anything is written (the
        // question doesn't offer it then, so this only guards the answer).
        if choice == .keepBoth, plan.hasConflicts, !plan.canKeepBoth {
            importError = L10n.text("Import failed: %@", L10n.text("Keep Both can't rename files that a subscription picked with them uses by name: %@.", plan.siblingConflicts.joined(separator: ", ")))
            return .failed
        }
        guard !Task.isCancelled else { return .cancelled }
        guard !importing else {
            importError = L10n.text("Another import or refresh is running. Try again when it finishes.")
            return .failed
        }
        importing = true; importError = nil; notice = nil
        defer { importing = false }
        var bookFailure: String?, bookNotice: String?
        if !books.isEmpty {
            let results = await NovelStore.shared.importLocalBooks(urls: books)
            let imported = results.filter { $0.book != nil }.count
            let failed = results.filter { $0.error != nil }
            if imported > 0 { bookNotice = L10n.text("Imported %lld book(s).", imported); notice = bookNotice }
            if !failed.isEmpty {
                bookFailure = failed.map { "\($0.fileName): \($0.error ?? "")" }.joined(separator: "\n")
            }
        }
        guard !rest.isEmpty else { importError = bookFailure; return bookFailure == nil ? .imported : .failed }
        guard !Task.isCancelled else { return .cancelled }
        // Everything this import writes, so a failed import puts back the copies it replaced (#1682).
        let batch = ImportedFiles.Batch()
        defer { batch.finish() }
        var copied: [URL] = []
        for (index, file) in rest.enumerated() {
            let planned = plan.items[index]
            let name = choice == .keepBoth ? planned.keptName : planned.name
            let scoped = file.startAccessingSecurityScopedResource()
            let result = Result { try batch.add(file, as: name) }
            if scoped { file.stopAccessingSecurityScopedResource() }
            guard case .success(let url) = result else {
                if case .failure(let error) = result {
                    Diagnostics.shared.failure("subscription", "import file ext=\(file.pathExtension)", error)
                    importError = [bookFailure, L10n.text("Import failed: %@", error.localizedDescription)]
                        .compactMap { $0 }.joined(separator: "\n")
                }
                do { try batch.restoreAll() }
                catch { importError = [importError, error.localizedDescription].compactMap { $0 }.joined(separator: "\n") }
                return .failed
            }
            if !copied.contains(url) { copied.append(url) }
        }
        let targets = ImportedFiles.subscriptions(among: copied)
        var failures = [bookFailure].compactMap { $0 }
        var added = 0
        for imported in targets {
            let failure = Task.isCancelled ? CancellationError().localizedDescription
                : await importTarget(address: imported.absoluteString, group: group)
            if let failure {
                failures.append(targets.count > 1 ? "\(imported.lastPathComponent): \(failure)" : failure)
                do { try batch.restore(targets.count == 1 ? copied : [imported]) }
                catch { failures.append(error.localizedDescription) }
            } else { added += 1 }
        }
        importError = failures.joined(separator: "\n")
        if importError?.isEmpty == true { importError = nil }
        // Each spider is one source; the last import's notice only counted its own.
        if added > 1, !targets.allSatisfy(ImportedFiles.isScript) { notice = L10n.text("Imported %lld subscriptions.", added) }
        else if targets.count > 1, added > 0 { notice = L10n.text("Imported sources: %lld · Live playlists: %lld", added, 0) }
        else if notice == nil { notice = bookNotice }
        return importError == nil ? .imported : .failed
    }

    /// Asks the page `presenter` whether the clashing picked files replace the copies already in the app or are kept
    /// beside them, after any question asked before it, and waits for the answer (`importConflicts`).
    private func askImportConflict(_ plan: ImportedFiles.Plan, presenter: UUID) async -> ImportConflictChoice {
        let names = plan.conflictingNames
        var existing: String?
        if names.count == 1 {
            let address = ImportedFiles.address(named: names[0]).absoluteString
            existing = subscriptions.first { $0.address == address }?.title
        }
        let conflict = ImportConflict(names: names, keptNames: plan.keptNames, existingTitle: existing, siblingNames: plan.siblingConflicts)
        return await importConflicts.ask(conflict, presenter: presenter)
    }
    /// Sources can be updated even in a profile without video subscriptions.
    var hasRefreshableSources: Bool {
        !subscriptions.isEmpty || lxSources.contains { $0.origin != nil }
            || MusicExtensionLibrary.shared.extensions.contains { $0.origin != nil }
            || livePlugins.contains { $0.source != nil }
            || !NovelStore.shared.lists.isEmpty || MangaStore.shared.sources.contains { $0.origin != nil }
    }

    func refreshSubscriptions() async { await refreshSubscriptions(mode: .onLaunch) }
    /// Update All, waiting for the other kinds of sources as well (the failure list's Try Again).
    func refreshAllSources() async {
        await refreshSubscriptions()
        await sourceRefresh?.value
    }

    private func refreshSubscriptions(mode: SubscriptionAutoUpdate) async {
        guard !importing, !Task.isCancelled else { return }
        sourceRefresh?.cancel()
        let entries = subscriptions.filter { $0.enabled && mode.isDue(fetched: documents[$0.address]?.importedAt) }
        var failed: [SourceRefresh.Failure] = []
        if !entries.isEmpty || mode == .onLaunch {
            importing = true; importError = nil; notice = nil
            failed = await fetch(entries)
            importing = false
        }
        RefreshFailures.shared.replace([.subscription], with: failed)
        if !failed.isEmpty {
            notice = L10n.text("%lld subscriptions could not be refreshed; their last copies stay in use.", failed.count)
        }

        // A slow script or repository must not keep the video import spinner up or prevent switching profiles.
        sourceRefresh = Task(priority: .utility) { [weak self] in
            let extensions = MusicExtensionLibrary.shared.extensions
            let failures = await SourceRefresh.run(mode)
            guard !Task.isCancelled, let self else { return }
            if extensions != MusicExtensionLibrary.shared.extensions { self.musicHomes.sourcesChanged(.ext) }
            RefreshFailures.shared.replace(SourceRefresh.Kind.libraries, with: failures)
        }
    }
    /// The key of Sources › Auto Update Subscriptions (a global setting, shared by profiles).
    static let autoUpdateIntervalKey = SubscriptionAutoUpdate.key
    /// Auto Update Subscriptions, when the app opens (or a profile opens): On Launch refreshes every enabled
    /// subscription; Every Day / 3 Days / 7 Days only the ones last fetched that long ago (#5736).
    func autoUpdateSubscriptions() async {
        let mode = SubscriptionAutoUpdate.current()
        guard mode != .off else { return }
        // The app's launch .task calls restoreSubscription() too, so an import can still be running
        // when this starts just after launch. refreshSubscriptions() drops a refresh while `importing`
        // is set, which silently lost the launch update (#3926). Wait for that import to finish
        // before refreshing, instead of letting the guard throw the update away.
        var waited = 0
        while importing, waited < 150 {
            try? await Task.sleep(for: .milliseconds(200))
            waited += 1
        }
        await refreshSubscriptions(mode: mode)
    }
    /// Reloads one subscription on its own, leaving the others' copies untouched (#2198). Only an enabled
    /// one has a copy to replace; a switched-off one is fetched when it is switched on.
    func refreshSubscription(_ entry: SubscriptionEntry) async {
        guard !importing, entry.enabled else { return }
        importing = true; importError = nil; notice = nil
        defer { importing = false }
        let failure = await fetch([entry]).first
        RefreshFailures.shared.update(.subscription, entry.address, failure: failure)
        if failure != nil {
            notice = L10n.text("%@ could not be refreshed; its last copy stays in use.", entry.title)
        }
    }
    /// After a CatPawOpen bundle's config center (`page`) closes: sources downloaded there are in the bundle's list only
    /// once it has started again and the list is read anew (#8765).
    func refreshBundle(of site: Site, page: URL?, origin: URL? = nil) async {
        guard site.raw["catPawOpen"] != nil, let entry = subscriptions.first(where: { entry in
            entry.enabled && (origin == nil || documents[entry.address]?.origin == origin)
                && documents[entry.address]?.sites.contains { $0.raw["catPawOpen"] != nil && $0.api == site.api } == true
        }) else { return }
        if let page { await CatPawOpen.restart(behind: page) }
        await refreshSubscription(entry)
    }
    func setSubscription(_ entry: SubscriptionEntry, enabled: Bool) async {
        // Its saved copy may still be decoding from launch; switching on uses that copy, not a refetch.
        if enabled { await deferredCopies?.value }
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { return }
        subscriptions[index].enabled = enabled
        saveSubscriptionList()
        if enabled, documents[entry.address] == nil { await restoreSubscription() } else { rebuildSubscription() }
    }
    /// Turns several subscriptions on or off with one save and one merge (#6827): a merge per subscription, as turning
    /// them one by one does, took a while for a list of hundreds.
    func setSubscriptions(_ addresses: Set<String>, enabled: Bool) async {
        if enabled { await deferredCopies?.value }
        var changed = false
        for index in subscriptions.indices where addresses.contains(subscriptions[index].address) && subscriptions[index].enabled != enabled {
            subscriptions[index].enabled = enabled
            changed = true
        }
        guard changed else { return }
        saveSubscriptionList()
        if enabled, subscriptions.contains(where: { addresses.contains($0.address) && documents[$0.address] == nil }) {
            await restoreSubscription()
        } else {
            rebuildSubscription()
        }
    }
    /// Switches one part of a subscription in or out of the merge (#5790).
    func setSubscriptionPart(_ entry: SubscriptionEntry, sites: Bool? = nil, live: Bool? = nil) {
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { return }
        if let sites { subscriptions[index].sitesEnabled = sites }
        if let live { subscriptions[index].liveEnabled = live }
        saveSubscriptionList()
        rebuildSubscription()
    }
    /// Sets the viewer's own note on a subscription (#6275); empty clears it.
    func noteSubscription(_ entry: SubscriptionEntry, to note: String) {
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { return }
        // Kept as typed, spaces and all; whitespace alone is no note.
        let value = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : note
        guard subscriptions[index].note != value else { return }
        subscriptions[index].note = value
        saveSubscriptionList()
    }
    /// Names a subscription in Settings and Sources; an empty name shows where it lives again.
    func renameSubscription(_ entry: SubscriptionEntry, to name: String) {
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }), subscriptions[index].name != name else { return }
        subscriptions[index].name = name
        saveSubscriptionList()
    }
    /// Points a subscription at another address: a mirror, or where it moved (#982). The new address must answer with a
    /// subscription. The entry keeps its name, place and switch, and what was saved against its sources (pins, hides,
    /// the source order, source health, Continue Watching, favorites, intro and outro times) follows it. Nil when it
    /// worked, else why not; nothing changes then.
    func changeSubscriptionAddress(_ entry: SubscriptionEntry, to typed: String) async -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != entry.address, !importing else { return nil }
        importing = true
        defer { importing = false }
        let url: URL, value: Subscription
        do {
            url = try WebAddress.resolve(typed: text)
            guard url.absoluteString != entry.address else { return nil }
            guard !subscriptions.contains(where: { $0.address == url.absoluteString }) else {
                return L10n.text("Another subscription already uses this address.")
            }
            guard case .subscription(let fetched) = try await http.subscriptionImport(url, fresh: true, radio: false) else {
                return L10n.text("This address doesn't hold a subscription. Add it as a new one instead.")
            }
            value = fetched
        } catch {
            Diagnostics.shared.failure("subscription", "change address host=\((try? WebAddress.resolve(typed: text))?.host() ?? "-")", error)
            return L10n.text("Couldn't load this address: %@", error.localizedDescription)
        }
        // The list may have changed while the address loaded.
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { return nil }
        guard !subscriptions.contains(where: { $0.address == url.absoluteString }) else {
            return L10n.text("Another subscription already uses this address.")
        }
        let old = savedCopy(of: entry)?.origin ?? URL(string: entry.address)
        var moved = subscriptions[index]
        moved.address = url.absoluteString
        subscriptions[index] = moved
        documents[entry.address] = nil; subscriptionErrors[entry.address] = nil
        if persistsChanges { try? FileManager.default.removeItem(at: file(for: entry)) }
        keep(value, for: moved, previousOrigin: old)
        saveSubscriptionList()
        rebuildSubscription()
        return nil
    }
    private func moveSavedState(from old: URL, to new: URL) {
        pinnedSources.moveOrigin(from: old, to: new)
        watchNowLayout.moveOrigin(from: old, to: new)
        pinnedTabs.moveOrigin(from: old, to: new)
        tabLayout.moveOrigin(from: old, to: new)
        hiddenSources.moveOrigin(from: old, to: new)
        hiddenHistorySources.moveOrigin(from: old, to: new)
        Incognito.shared.moveOrigin(from: old, to: new)
        searchSources.moveOrigin(from: old, to: new)
        sourceOrder.moveOrigin(from: old, to: new)
        sourceFolders.moveOrigin(from: old, to: new)
        sourceAliases.moveOrigin(from: old, to: new)
        sourceLines.moveOrigin(from: old, to: new)
        SourceHealth.shared.moveOrigin(from: old, to: new)
        playbackHistory.moveOrigin(from: old, to: new)
        favorites.moveOrigin(from: old, to: new)
        videoPlaylists.moveOrigin(from: old, to: new)
        EpisodeSkipSettings.moveOrigin(from: old, to: new, defaults: playbackDefaults)
        TitleSpeed.moveOrigin(from: old, to: new, defaults: playbackDefaults)
        TitlePicture.moveOrigin(from: old, to: new, defaults: playbackDefaults)
    }
    func removeSubscription(_ entry: SubscriptionEntry) { removeSubscriptions([entry.address]) }
    /// Removes several subscriptions and their saved copies, then merges what is left once.
    func removeSubscriptions(_ addresses: Set<String>) {
        let removed = subscriptions.filter { addresses.contains($0.address) }
        guard !removed.isEmpty else { return }
        let removedLiveSources = removed.flatMap { savedCopy(of: $0)?.lives ?? [] }
        // What was saved for the removed subscriptions alone: their own Source Variables, cookies and drive
        // answers are keyed by the config each site reads `ENV` under. A config another subscription still
        // answers from keeps its values, and every subscription's values are never touched.
        func configs(of entries: [SubscriptionEntry]) -> Set<String> {
            var found: Set<String> = []
            for entry in entries {
                found.insert(entry.address)
                if let document = savedCopy(of: entry) {
                    found.insert(document.origin.absoluteString)
                    for site in document.sites { found.insert(site.origin(or: document.origin).absoluteString) }
                }
            }
            return found
        }
        let orphaned = configs(of: removed).subtracting(configs(of: subscriptions.filter { !addresses.contains($0.address) }))
        subscriptions.removeAll { addresses.contains($0.address) }
        for entry in removed {
            documents[entry.address] = nil; subscriptionErrors[entry.address] = nil
            if persistsChanges { try? FileManager.default.removeItem(at: file(for: entry)); removeImportedFile(entry.address) }
        }
        saveSubscriptionList()
        rebuildSubscription()
        if !orphaned.isEmpty {
            SourceVariables.forget(configs: orphaned)
            SourceCookies.forget(configs: orphaned)
            Task { await DriveAccess.shared.revoke(configs: orphaned) }
        }
        pruneLiveFavorites(from: removedLiveSources)
    }
    /// Removing a live subscription must not leave its channels in Favorites: their addresses still play, so a stale
    /// heart keeps working with no visible source (#5655).
    private func pruneLiveFavorites(from removed: [LiveSource]) {
        // A playlist another subscription still lists keeps its favorites.
        let remaining = Set(allLiveSources.map(\.id))
        let sources = removed.filter { !remaining.contains($0.id) }
        guard !sources.isEmpty else { return }
        favorites.removeLive(sourceIDs: Set(sources.map(\.id)))
        Task { @MainActor in
            var channelIDs = Set<String>()
            for source in sources {
                guard let playlist = try? await HTTPClient().playlist(source) else { continue }
                for channel in playlist.channels {
                    channelIDs.insert(channel.id)
                    for line in channel.lines { channelIDs.insert(line.id) }
                }
            }
            favorites.removeLive(channelIDs: channelIDs)
        }
    }
    /// Moves subscriptions to another place, as a drag in Arrange Subscriptions does (#1184).
    func moveSubscriptions(fromOffsets source: IndexSet, toOffset destination: Int) {
        let before = subscriptions.map(\.address)
        subscriptions.move(fromOffsets: source, toOffset: destination)
        guard subscriptions.map(\.address) != before else { return }
        saveSubscriptionList()
        rebuildSubscription()
    }
    /// Moves a subscription to the top or the bottom of the list (Apple TV's subscription page, which has no drag).
    func moveSubscription(_ entry: SubscriptionEntry, toTop: Bool) {
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { return }
        moveSubscriptions(fromOffsets: IndexSet(integer: index), toOffset: toTop ? 0 : subscriptions.count)
    }
    /// Moves a subscription one place up (-1) or down (1); earlier subscriptions win duplicate sources.
    func moveSubscription(_ entry: SubscriptionEntry, by offset: Int) {
        guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }),
              subscriptions.indices.contains(index + offset) else { return }
        subscriptions.swapAt(index, index + offset)
        saveSubscriptionList()
        rebuildSubscription()
    }

    /// Dragging a subscription card onto another (#5911): the dragged card
    /// takes the dropped-on card's place. Addresses are the identity, so
    /// subscriptions filed away into a collection keep their place in the
    /// full order.
    func moveSubscription(address: String, toAddress: String) {
        guard address != toAddress,
              let source = subscriptions.firstIndex(where: { $0.address == address }),
              let destination = subscriptions.firstIndex(where: { $0.address == toAddress }) else { return }
        moveSubscriptions(fromOffsets: IndexSet(integer: source),
                          toOffset: source < destination ? destination + 1 : destination)
    }

    /// The pages' subscriptions in the order the Sources page shows them. A group is only there while it has a source
    /// to show, so this is not always the whole `subscriptions` list: a turned-off subscription, or one whose sources
    /// are all hidden, has no chip.
    private func shownSubscriptions(includeHidden: Bool) -> [String] {
        sourceGroups(includeHidden: includeHidden).compactMap { group -> String? in
            guard case .subscription(let value) = group.kind else { return nil }
            return value
        }
    }
    /// Moves a subscription one place left (-1) or right (1) among the ones the page shows. The chips' buttons asked
    /// for the neighbour's address instead, which is a drop onto it: a group that had already moved past that
    /// neighbour was put back where it came from, so tapping Move Left twice never got it to the left (#5429).
    func moveSourceGroup(_ address: String, by offset: Int, includeHidden: Bool) {
        let shown = shownSubscriptions(includeHidden: includeHidden)
        guard let index = shown.firstIndex(of: address), shown.indices.contains(index + offset) else { return }
        var next = shown
        next.swapAt(index, index + offset)
        subscriptions = SubscriptionOrder.applying(displayed: next, to: subscriptions)
        saveSubscriptionList()
        rebuildSubscription()
    }

    /// Moves a subscription to the front or the back of the ones the page shows, in one tap: with a few
    /// hundred groups, stepping one place at a time never gets a new one to the front (#5008, #6648).
    /// The same shown-list mapping as the one-place move, so a group with no chip (turned off, or all
    /// its sources hidden) keeps its place in the full order.
    func moveSourceGroup(_ address: String, toFront: Bool, includeHidden: Bool) {
        let shown = shownSubscriptions(includeHidden: includeHidden)
        let next = SubscriptionOrder.moving(address, toFront: toFront, in: shown)
        guard next != shown else { return }
        subscriptions = SubscriptionOrder.applying(displayed: next, to: subscriptions)
        saveSubscriptionList()
        rebuildSubscription()
    }

    /// Fetches subscriptions side by side, keeps what arrives, and shows the merged result. A
    /// subscription that turns out to be a directory is replaced by the ones it lists, switched off.
    /// Returns the entries that failed, each with why; their last copies stay. With a `limit` in seconds, one that takes
    /// longer fails; `arrived` hears how many are done.
    @discardableResult
    private func fetch(_ entries: [SubscriptionEntry], limit: Double? = nil, arrived: ((Int) -> Void)? = nil) async -> [SourceRefresh.Failure] {
        // A file added on another device has no copy here to read. Its row says so; it is not fetched, counted or
        // reported as a failed refresh (#842).
        let entries = entries.filter { entry in
            guard ImportedFiles.isMissing(entry.address) else { return true }
            subscriptionErrors[entry.address] = ImportedFiles.missingMessage
            return false
        }
        // Whether a switched-off one is kept as a live list shows in its saved copy, still decoding just after launch.
        if entries.contains(where: { !$0.enabled }) { await deferredCopies?.value }
        let http = http
        // Twelve subscriptions at a time: a refresh can name dozens, and fetching them all at once held
        // every subscription document in flight (and decoding) together. Results still arrive one by
        // one, in the order they finish, and `arrived` still hears each one.
        // A live list already kept stays one, even when all its entries are marked as radio.
        let asked = entries.map { (entry: $0, radio: documents[$0.address] == nil) }
        let results = await withTaskGroup(of: (SubscriptionEntry, Result<SubscriptionImport, any Error>).self) { group in
            var pending = asked.makeIterator()
            func next() {
                guard !Task.isCancelled, let (entry, radio) = pending.next() else { return }
                group.addTask {
                    do {
                        let url = try WebAddress.resolve(entry.address)
                        guard let limit else { return (entry, .success(try await http.subscriptionImport(url, fresh: true, radio: radio))) }
                        return (entry, .success(try await AgentToolKit.withTimeout(limit) { try await http.subscriptionImport(url, fresh: true, radio: radio) }))
                    } catch is AgentToolError { return (entry, .failure(URLError(.timedOut))) }
                    catch { return (entry, .failure(error)) }
                }
            }
            for _ in 0..<12 { next() }
            var all: [(SubscriptionEntry, Result<SubscriptionImport, any Error>)] = []
            for await result in group { all.append(result); arrived?(all.count); next() }
            return all
        }
        var failures: [SourceRefresh.Failure] = []
        func fail(_ entry: SubscriptionEntry, _ error: Error) {
            subscriptionErrors[entry.address] = error.localizedDescription
            failures.append(.init(.subscription, item: entry.address, name: entry.title, reason: SourceRefresh.reason(error)))
        }
        // An entry a directory (多仓) listed, or one whose address changed kind, can hold anything
        // `subscriptionImport` tells apart. Route each kind where adding the address by hand would
        // put it, instead of leaving a switched-on row that only reports its kind; the placeholder
        // entry then goes, since the list now lives in its own section (and, for book and comic
        // lists, under Subscriptions too). Every receiver keys on the address, so one already
        // added by hand is refreshed in place, never duplicated.
        var routed: Set<String> = []
        for (entry, result) in results {
            // The list may have changed while the fetch ran: a subscription removed meanwhile must not
            // have its copy written back (an orphan no row names), nor its new kind routed into another
            // library, nor a failure recorded against it. The directory case below already rechecked.
            guard subscriptions.contains(where: { $0.address == entry.address }) else { continue }
            let url = try? WebAddress.resolve(entry.address)
            let name = entry.name.isEmpty ? nil : entry.name
            switch result {
            case .success(.subscription(let value)): keep(value, for: entry)
            case .success(.directory(let listed)):
                guard let index = subscriptions.firstIndex(where: { $0.address == entry.address }) else { continue }
                let known = Set(subscriptions.map(\.address))
                subscriptions.replaceSubrange(index...index, with: listed.filter { !known.contains($0.address) })
            case .success(.comicSources):
                guard let url else { continue }
                MangaStore.shared.addRepository(url, name: name)
                routed.insert(entry.address)
            case .success(.novelSources(_, let data)):
                guard let url else { continue }
                do {
                    try NovelStore.shared.addList(url, data: data, name: name)
                    routed.insert(entry.address)
                } catch { fail(entry, error) }
            case .success(.radioPlaylist(let stations)):
                guard let url else { continue }
                RadioStations.shared.keep(stations, from: url, name: name)
                routed.insert(entry.address)
            case .success(.novelIndex(let offers)):
                NovelStore.shared.offer(offers)
                routed.insert(entry.address)
            case .success(.alist(let servers)):
                _ = try? AListServers.add(servers)
                routed.insert(entry.address)
            case .success(.lxMusicSource(let script)):
                guard let url else { continue }
                do {
                    _ = try await LXSourceLibrary.shared.add(script: script, origin: ImportedFiles.isImported(url.absoluteString) ? nil : url)
                    routed.insert(entry.address)
                } catch { fail(entry, error) }
            case .success(.feed(let address, let document)) where PodcastFeed.isPodcast(document):
                // A feed of sound files goes to Music › Podcasts, as it does when added (#7406).
                let episodes = PodcastFeed.episodes(document, feed: address)
                podcasts.subscribe(PodcastFeed.show(document, feed: address, episodes: episodes), episodes: episodes)
                routed.insert(entry.address)
            case .success(.feed(let address, let document)):
                _ = FeedLibrary.shared.add(address, document: document)
                routed.insert(entry.address)
            case .success(.feedList(let outlines)):
                _ = importFeedList(outlines)
                routed.insert(entry.address)
            case .failure(let error):
                Diagnostics.shared.failure("subscription", "refresh host=\(URL(string: entry.address)?.host() ?? "-")", error)
                fail(entry, error)
            }
        }
        if !routed.isEmpty {
            subscriptions.removeAll { routed.contains($0.address) }
            for address in routed { documents[address] = nil; subscriptionErrors[address] = nil }
        }
        saveSubscriptionList()
        // A refresh brings new copies of the same subscriptions, so what is on screen stays: Update on Launch finishing
        // mid-search emptied the search and showed recent searches again (#4488). A search started after it asks the new
        // copies (`SearchModel.search` starts over when the subscription changes).
        rebuildSubscription(resetting: false)
        return failures
    }
    /// Adds what an OPML list names: article feeds to RSS, as always, and outlines marked
    /// `type="podcast"` to Music › Podcasts, unfetched until Podcasts refreshes them. A podcast
    /// that an earlier import put in RSS moves across instead of staying in both. No fetch and
    /// no per-feed save here, so a list of thousands costs one save per library.
    /// Returns how many were new, and how many of the list's outlines were podcasts.
    private func importFeedList(_ outlines: [FeedOutline]) -> (added: Int, podcasts: Int) {
        let shows = outlines.filter { $0.kind == .podcast }
        let articles = shows.isEmpty ? outlines : outlines.filter { $0.kind == .article }
        var added = FeedLibrary.shared.add(articles)
        if !shows.isEmpty {
            added += podcasts.add(shows)
            FeedLibrary.shared.remove(Set(shows.map(\.address)))
        }
        return (added, shows.count)
    }
    private func keep(_ value: Subscription, for entry: SubscriptionEntry, previousOrigin: URL? = nil) {
        if let old = entry.replaceCopy(with: value, in: &documents, previousOrigin: previousOrigin) {
            moveSavedState(from: old, to: value.origin)
        }
        subscriptionErrors[entry.address] = nil
        DeveloperServer.shared.follow(value)
        if persistsChanges, let data = try? JSONEncoder().encode(value) { try? Self.save(data, to: file(for: entry)) }
    }
    private func saveSubscriptionList() {
        guard persistsChanges else { return }
        // Never an empty list over a damaged one: that would finish the loss the set-aside copy was kept from,
        // and sync the empty list to the viewer's other devices. A list with something in it saves as usual.
        guard !subscriptionListWasDamaged || !subscriptions.isEmpty else { return }
        // A failed encode keeps the saved list, and tells sync nothing changed.
        guard defaults.setEncoded(subscriptions, forKey: "subscriptions") else { return }
        if !subscriptions.isEmpty { subscriptionListWasDamaged = false }
        cloudSync?.changed("subscriptions")
        cloudSync?.changed("importedFiles")
    }
    /// The podcasts' file, or nil (memory only, logged) when it can't be opened.
    private static func openPodcastStore() -> PodcastStore? {
        do { return try PodcastStore() } catch {
            Diagnostics.shared.record(.error, "podcasts", "open failed: \(error)")
            return nil
        }
    }

    /// Favorites, Continue Watching, subscriptions and the viewer's pins, hides and order follow them to their other
    /// devices. Continue Watching changes every few seconds while a video plays, so it waits longer between writes.
    private func setUpCloudSync() {
        guard let sync = cloudSync else { return }
        let favorites = favorites, history = playbackHistory, pinned = pinnedSources, tabs = pinnedTabs, layout = tabLayout, hidden = hiddenSources, order = sourceOrder, folders = sourceFolders
        let historyHidden = hiddenHistorySources
        let aliases = sourceAliases
        let hiddenLive = hiddenLiveSources, searched = searchSources, watchNow = watchNowLayout
        let followed = followedShows
        let titles = followedTitles
        sync.register("favorites", current: { favorites.syncValues }, apply: { favorites.adopt($0) })
        sync.register("followedShows", current: { followed.syncValues }, apply: { followed.adopt($0) })
        sync.register("followedTitles", current: { titles.syncValues }, apply: { titles.adopt($0) })
        sync.register("favoriteShows", current: { titles.series.syncValues }, apply: { titles.series.adopt($0) })
        sync.register("history", delay: .seconds(30), modifiedAt: { $0.changedAt },
                      current: { Dictionary(history.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { history.adopt($0.map(\.value)) })
        sync.register("subscriptions", current: { [weak self] in self?.syncedSubscriptions ?? [:] }, apply: { [weak self] in self?.adoptSubscriptions($0) })
        // After the list, so a file arrives in the same merge as the subscription that names it (#1235).
        // Files take what the other kinds leave of iCloud's room, from 160 KB up to 512 KB compressed.
        sync.register("importedFiles", limit: ImportedFiles.largestSyncBudget + 64 * 1024,
                      current: { [weak self] in self?.syncedImportedFiles ?? [:] },
                      apply: { [weak self] items in
                          guard ImportedFiles.adopt(Dictionary(items.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })) else { return }
                          Task { await self?.restoreSubscriptionWhenIdle() }
                      })
        sync.register("pinnedSources", current: { CloudSync.ranks(pinned.savedKeys) }, apply: { pinned.adopt(CloudSync.ordered($0)) })
        sync.register("watchNowLayout", migrateID: WatchNowLayout.migratedID, current: { CloudSync.ranks(watchNow.savedKeys) }, apply: { watchNow.adopt(CloudSync.ordered($0)) })
        sync.register("pinnedTabs", current: { CloudSync.ranks(tabs.savedKeys) }, apply: { tabs.adopt(CloudSync.ordered($0)) })
        sync.register("tabOrder", current: { CloudSync.ranks(layout.savedOrderKeys) }, apply: { layout.adoptOrder(CloudSync.ordered($0)) })
        sync.register("hiddenTabs", current: { Dictionary(layout.savedHiddenKeys.map { ($0, true) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { layout.adoptHidden($0.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.id)) })
        sync.register("hiddenSources", current: { Dictionary(hidden.savedKeys.map { ($0, true) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { hidden.adopt($0.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.id)) })
        sync.register("hiddenHistorySources", current: { Dictionary(historyHidden.savedKeys.map { ($0, true) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { historyHidden.adopt($0.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.id)) })
        sync.register("searchSources", current: { Dictionary(searched.syncItems.map { ($0, true) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { searched.adoptSync($0.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.id)) })
        sync.register("hiddenLiveSources", current: { Dictionary(hiddenLive.savedKeys.map { ($0, true) }, uniquingKeysWith: { first, _ in first }) },
                      apply: { hiddenLive.adopt($0.sorted { ($0.stamp, $0.id) < ($1.stamp, $1.id) }.map(\.id)) })
        sync.register("sourceOrder", current: { CloudSync.ranks(order.savedKeys) }, apply: { order.adopt(CloudSync.ordered($0)) })
        // Only "on" is an item: a new device's default (off) is no change, so it can't switch the order off everywhere.
        sync.register("sourceOrderOn", current: { order.enabled ? ["on": true] : [:] }, apply: { if order.enabled == $0.isEmpty { order.enabled = !$0.isEmpty } })
        sync.register("sourceFolders", current: { folders.syncValues }, apply: { folders.adopt($0.map(\.value)) })
        // The viewer's names and notes for sources (#7202).
        sync.register("sourceAliases", current: { aliases.syncValues },
                      apply: { aliases.adopt(Dictionary($0.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })) })
        // AList, WebDAV and Emby servers, by address only: passwords stay in the local file (#2884).
        sync.register("alistServers", current: { AListServers.syncValues }, apply: { AListServers.adopt($0) })
        // The listener's playlists, liked albums and playlists, and liked artists (#1982, #4851, #5389). Liked songs are
        // favorites, above. A playlist too big for iCloud's room goes by name only (`MusicPlaylists.syncValues`).
        let playlists = playlists
        sync.register("musicPlaylists", current: { playlists.syncValues() }, apply: { playlists.adopt($0) })
        sync.register("musicCollections", current: { favorites.collectionSyncValues }, apply: { favorites.adoptCollections($0) })
        sync.register("musicArtists", current: { favorites.artistSyncValues }, apply: { favorites.adoptArtists($0) })
        // Liked songs of the listener's own servers and folders, apart from "favorites", which older builds read whole.
        sync.register("musicOwnSongs", current: { favorites.ownSongSyncValues }, apply: { favorites.adoptOwnSongs($0) })
        // Recently Played, as Continue Watching and Continue Reading are: newest change wins (#10359).
        let musicLibrary = music.library
        sync.register("musicHistory", delay: .seconds(30), modifiedAt: { $0.playedAt },
                      current: { musicLibrary.historySyncValues }, apply: { musicLibrary.adoptHistory($0) })
        // The Favorites page's pins and folders (#7190, #1540), apart from "favorites" for the same reason.
        sync.register("favoritePins", current: { favorites.pinSyncValues }, apply: { favorites.adoptPins(CloudSync.ordered($0)) })
        sync.register("favoriteFolders", current: { favorites.folderSyncValues }, apply: { favorites.adoptFolders($0.map(\.value)) })
        // Podcast subscriptions, and the newest listening places (#7406), as Continue Watching's are: newest change wins.
        let podcasts = podcasts
        sync.register("podcasts", current: { podcasts.syncValues }, apply: { podcasts.adopt($0) })
        sync.register("podcastProgress", delay: .seconds(30), modifiedAt: { $0.updated },
                      current: { podcasts.progressSyncValues() }, apply: { podcasts.adoptProgress($0) })
        podcasts.onShowsChange = { sync.changed("podcasts") }
        podcasts.onProgressChange = { sync.changed("podcastProgress") }
        favorites.onPinsChange = { sync.changed("favoritePins") }
        favorites.onFoldersChange = { sync.changed("favoriteFolders") }
        playlists.onChange = { sync.changed("musicPlaylists") }
        favorites.onCollectionsChange = { sync.changed("musicCollections") }
        favorites.onArtistsChange = { sync.changed("musicArtists") }
        favorites.onOwnSongsChange = { sync.changed("musicOwnSongs") }
        music.library.onHistoryChange = { sync.changed("musicHistory") }
        favorites.onChange = { sync.changed("favorites") }
        followed.onChange = { sync.changed("followedShows") }
        titles.onChange = { sync.changed("followedTitles") }
        titles.series.onChange = { sync.changed("favoriteShows") }
        history.onChange = { sync.changed("history") }
        pinned.onChange = { sync.changed("pinnedSources") }
        watchNow.onChange = { sync.changed("watchNowLayout") }
        tabs.onChange = { sync.changed("pinnedTabs") }
        layout.onChange = { sync.changed("tabOrder"); sync.changed("hiddenTabs") }
        hidden.onChange = { sync.changed("hiddenSources") }
        historyHidden.onChange = { sync.changed("hiddenHistorySources") }
        hiddenLive.onChange = { sync.changed("hiddenLiveSources") }
        searched.onChange = { sync.changed("searchSources") }
        order.onChange = { sync.changed("sourceOrder"); sync.changed("sourceOrderOn") }
        folders.onChange = { sync.changed("sourceFolders") }
        aliases.onChange = { sync.changed("sourceAliases") }
        let lines = sourceLines
        sync.register("sourceLines", current: { lines.syncValues }, apply: { lines.adopt($0) })
        lines.onChange = { sync.changed("sourceLines") }
        if alistServersObserver == nil {
            alistServersObserver = NotificationCenter.default.addObserver(forName: AListServers.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cloudSync?.changed("alistServers") }
            }
        }
        setUpSourceSync(sync)
    }
    /// What people collect by hand besides video subscriptions (#3023, #3014, #2983, #2165): music sources and extensions,
    /// comic sources and repositories, book source lists and switches, live plugins, the comic favorites and Continue
    /// Reading, and the bookshelf with its reading places. Reading places wait longer between writes, like Continue Watching.
    private func setUpSourceSync(_ sync: CloudSync) {
        let lx = LXSourceLibrary.shared, extensions = MusicExtensionLibrary.shared, manga = MangaSources.shared
        let novels = NovelSources.shared, plugins = LivePlugins.main
        let skipDefaults = playbackDefaults
        sync.register("episodeSkipTimes", current: { EpisodeSkipSettings.syncValues(defaults: skipDefaults) },
                      apply: { EpisodeSkipSettings.adopt($0, defaults: skipDefaults) })
        sync.register("musicSources", current: { lx.syncValues }, apply: { lx.adopt($0) })
        // The play order itself (#8367), ranked like the pinned sources: provider IDs only, no channel keys.
        sync.register("musicSearchOrder", current: { CloudSync.ranks(MusicSearchOrder.saved().map(\.rawValue)) },
                      apply: { MusicSearchOrder.adopt(CloudSync.ordered($0).map(MusicProviderID.init(rawValue:))) })
        sync.register("musicExtensions", current: { extensions.syncValues }, apply: { extensions.adopt($0) })
        #if !os(tvOS)
        // Each extension's Allow for Source Variables and cookies (#7304), after the extensions so one arriving takes
        // its answer in the same merge. Apple TV never asks, and takes none.
        sync.register("musicExtensionAccess", current: { extensions.accessSyncValues() }, apply: { extensions.adoptAccess($0) })
        #endif
        sync.register("mangaRepositories", current: { manga.syncRepositories }, apply: { manga.adoptRepositories($0) })
        sync.register("mangaSources", current: { manga.syncValues }, apply: { manga.adopt($0) })
        sync.register("novelLists", current: { novels.syncLists }, apply: { novels.adoptLists($0) })
        sync.register("novelSwitches", current: { novels.syncSwitches }, apply: { novels.adoptSwitches($0) })
        sync.register("livePluginSources", current: { plugins.syncSources }, apply: { plugins.adoptSources($0) })
        sync.register("livePlugins", current: { plugins.syncInstalled }, apply: { plugins.adoptInstalled($0) })
        sync.register("mangaFavorites", current: { MangaLibrary.syncValues(MangaStore.shared.favorites) },
                      apply: { MangaStore.shared.adoptFavorites($0) })
        sync.register("mangaHistory", delay: .seconds(30), modifiedAt: { $0.updated }, current: { MangaLibrary.syncValues(MangaStore.shared.history) },
                      apply: { MangaStore.shared.adoptHistory($0) })
        // A book's place orders by when it moved; its bookmarks by when they were noticed, keeping the newer place
        // (`CloudSyncLedger.note`).
        sync.register("novelShelf", delay: .seconds(30), movedAt: { $0.updated }, combining: NovelLibrary.combining,
                      current: { NovelLibrary.syncValues(NovelStore.shared.shelf) }, apply: { NovelStore.shared.adoptShelf($0) })
        guard sourceSyncObservers.isEmpty else { return }
        let kinds: [(Notification.Name, [String])] = [
            (EpisodeSkipSettings.changed, ["episodeSkipTimes"]),
            (LXSourceLibrary.changed, ["musicSources"]),
            (MusicSearchOrder.changed, ["musicSearchOrder"]),
            (MusicExtensionLibrary.changed, ["musicExtensions", "musicExtensionAccess"]),
            (MusicExtensionAccess.changed, ["musicExtensionAccess"]),
            (MangaSources.changed, ["mangaRepositories", "mangaSources"]),
            (NovelSources.savedNotification, ["novelLists", "novelSwitches"]),
            (LivePlugins.changed, ["livePluginSources", "livePlugins"]),
            (MangaStore.favoritesChanged, ["mangaFavorites"]),
            (MangaStore.historyChanged, ["mangaHistory"]),
            (NovelStore.shelfChanged, ["novelShelf"]),
        ]
        sourceSyncObservers = kinds.map { name, keys in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { for key in keys { self?.cloudSync?.changed(key) } }
            }
        }
    }
    /// The imported files' budget in iCloud now: what the other kinds leave of its room.
    var importedFilesSyncBudget: Int {
        ImportedFiles.syncBudget(room: cloudSync?.room(for: "importedFiles"))
    }
    private var syncedImportedFiles: [String: String] {
        ImportedFiles.syncedTexts(for: subscriptions.map(\.address), budget: importedFilesSyncBudget)
    }
    private var syncedSubscriptions: [String: SyncedSubscription] {
        Dictionary(subscriptions.enumerated().map { ($0.element.address, SyncedSubscription(entry: $0.element, rank: $0.offset)) },
                   uniquingKeysWith: { first, _ in first })
    }
    /// Subscriptions another device added, renamed, switched, moved or removed. A new one that is on loads.
    private func adoptSubscriptions(_ synced: [CloudSyncItem<SyncedSubscription>]) {
        let next = synced.sorted { ($0.value.rank, $0.id) < ($1.value.rank, $1.id) }.map(\.value.entry)
        guard next != subscriptions else { return }
        let kept = Set(next.map(\.address))
        for entry in subscriptions where !kept.contains(entry.address) {
            documents[entry.address] = nil; subscriptionErrors[entry.address] = nil
            try? FileManager.default.removeItem(at: file(for: entry))
            removeImportedFile(entry.address)
        }
        subscriptions = next
        saveSubscriptionList()
        if subscriptions.contains(where: { $0.enabled && documents[$0.address] == nil }) { Task { await restoreSubscriptionWhenIdle() } }
        else { rebuildSubscription() }
    }
    // MARK: Backup & Restore (#3020, #3057, #2918, #3049, #2914)

    /// App-wide preferences a backup carries: how the app looks and plays, not caches or sign-ins.
    static let backupSettings: [String: BackupValue.Kind] = [
        "app.appearance": .string, DanmakuPreference.key: .bool, VideoEnhancement.upscaleKey: .bool, VideoEnhancement.smoothKey: .bool,
        VideoEnhancement.hdrKey: .bool, TMDBMatch.key: .bool, MetadataProxy.key: .bool, ErrorReports.key: .bool, PlaybackSkipLookup.enabledKey: .bool, PlaybackInfo.key: .bool,
        DolbyVisionFEL.key: .bool, ObjectAudio.key: .bool, HeadphoneSurround.key: .bool,
        // General and appearance
        "iconStyle": .string, "colorTheme": .string, "showsMediaBadges": .bool, MediaBadgeSetting.hiddenKey: .string, "content.appScript": .bool,
        CoverShapePreference.key: .string, HeroTintPreference.key: .bool, HomeHeroPosterPreference.key: .bool, PosterTitlePreference.key: .bool,
        "subscriptions.autoUpdateInterval": .int, "followUpdateAlertsEnabled": .bool, "showsHistoryFileDetails": .bool, "live.onAirBadges": .bool, "favorites.hideOfflineLive": .bool,
        WatchNowHeroTitle.key: .string, BaiduQuality.key: .string,
        // The Music page's Edit Layout (#9128)
        MusicHomeSection.orderKey: .string, MusicHomeSection.hiddenKey: .string, MusicBrowse.hiddenShelvesKey: .string,
        MusicBrowse.shelfOrderKey: .string, MusicLibraryOrder.key: .string, MusicBrowse.shelfStyleKey: .string, MusicEnhancer.key: .bool,
        // Discover's Edit Layout (#6890)
        "discover.sectionOrder": .string, "discover.hiddenSections": .string, "discover.doubanShown": .bool,
        "discover.doubanMoviesShown": .bool, "discover.doubanSeriesShown": .bool, "discover.doubanVarietyShown": .bool,
        "discover.autoplayTrailers": .bool, "discover.autoSearchSources": .bool, "favorites.discoverMovies": .bool,
        // Playback
        "playback.qualityDefault": .string, "player.playbackSpeed": .double, "player.fineSpeedControl": .bool, "player.controlsStyle": .string,
        "player.skipAds": .bool, CloudflareCheckWindows.key: .bool, "player.showsTags": .bool, "live.playLastChannel": .bool, LiveChannelZap.selectKey: .bool, RemoteEpisodeStep.key: .bool, "live.mergePlaylists": .bool, ChannelLogoAddress.key: .string,
        "videoSDRToHDRStrength": .string, "player.networkSpeed": .bool, "player.infoHideAfter": .double,
        "player.bufferAhead": .int, BufferAhead.capKey: .int, PreferredCloudLine.key: .string, PreferredCloudLine.orderKey: .string,
        // Return to Video Page at End (#1827).
        PlaybackEndReturn.key: .bool,
        PlayerButtons.sourceKey: .bool,
        "tmdbKeepSourceIntro": .bool, "subtitleSearchSeconds": .double, "watchPage.autoPlay": .bool, "watchPage.startsFullScreen": .bool,
        "watchPage.autoPlaySeries": .bool, "player.fullScreenOrientation": .string, "player.startsMuted": .bool,
        "downloads.portraitPlayback": .bool, "player.tags.look": .string, "player.tags.size": .string, PlaybackTagStyle.badgeBackgroundKey: .bool,
        // Controls, gestures and player buttons
        PlayerButtons.speedKey: .bool, PlayerButtons.episodesKey: .bool,
        "player.keepControlsVisible": .bool, "player.controlsHideDelay": .double, "player.lockSide": .string, "player.backgroundSound": .bool,
        LockPause.key: .bool, SilentSwitch.key: .bool, "player.pauseOnSettings": .bool, PictureInPicturePreference.returnsFullScreenKey: .bool, TVPlayerClock.alwaysKey: .bool, TVPlayerClock.Mode.key: .string, TVPlayerClock.Corner.key: .string, PlayerHourlyClock.key: .bool,
        "player.doubleTap": .string, "player.holdSpeed": .double, "player.skipSeconds": .double, PictureSeek.spanKey: .double, "player.slidesLevels": .bool, PictureSlide.episodesKey: .bool, PictureSlide.rightEpisodesKey: .bool,
        "player.scrubThumbnails": .bool, "player.button.pictureSize": .bool, "player.button.pictureAspect": .bool, "player.button.danmaku": .bool, "player.button.subtitles": .bool,
        PictureAspect.byOrientationKey: .bool,
        "player.button.rotate": .bool, "player.button.saveFrame": .bool, "player.button.favorite": .bool, PlayerButtons.skipKey: .bool, PlayerButtons.audioKey: .bool, MiniProgress.key: .bool, TimeBesideBar.key: .bool, FinishTime.key: .bool,
        // Danmaku
        "danmakuArea": .int, "danmakuFontSize": .double, "danmakuOpacity": .double, "danmakuSpeed": .double,
        "danmakuLineSpacing": .double, "danmakuDensity": .int, "danmakuScroll": .bool, "danmakuTop": .bool,
        "danmakuBottom": .bool, "danmakuShowsColors": .bool, "danmakuBlockedWords": .string, "danmakuAutoMatch": .bool,
        "danmakuOfficialLookup": .bool, ViewerDanmaku.enabledKey: .bool, BilibiliDanmakuTarget.enabledKey: .bool,
        // Live TV: a channel's lines quickest first (#5516)
        LiveLineRanking.sortsKey: .bool,
    ]
    /// The keys every backup before `settingsKeys` (#6342) held. Replace clears only these when such a backup lacks one;
    /// a key added to the list since is left as this device has it.
    static let legacyBackupSettings: Set<String> = [
        "app.appearance", DanmakuPreference.key, VideoEnhancement.upscaleKey, VideoEnhancement.smoothKey, VideoEnhancement.hdrKey,
        TMDBMatch.key, MetadataProxy.key, ErrorReports.key, PlaybackSkipLookup.enabledKey, PlaybackInfo.key,
    ]

    /// The backup's app-wide preferences this build takes, and the keys whose value it refused. A key added since the
    /// first list (#6342) is taken only as a value its Settings row could hold (the assistant's catalog checks the same
    /// way: a choice among the row's choices, a number in its range, on or off): a damaged or hand-edited file, or a
    /// value only another platform offers (Custom colours, which the backup doesn't carry), leaves this device's own.
    static func restorableSettings(_ settings: [String: BackupValue]) -> (accepted: [String: BackupValue], refused: Set<String>) {
        var accepted: [String: BackupValue] = [:], refused: Set<String> = []
        let catalog = AgentSettingsCatalog.settings
        for (key, value) in settings {
            if legacyBackupSettings.contains(key) { accepted[key] = value; continue }
            // Edit Layout lives on Discover, outside the Settings catalog. Featured Titles is fixed
            // at the top, and Douban's visibility has its own switch.
            if key == "discover.sectionOrder" || key == "discover.hiddenSections" {
                let fixed: DiscoverSection = key == "discover.sectionOrder" ? .hero : .douban
                guard case .string(let text) = value, Self.validSections(text, excluding: fixed) else {
                    refused.insert(key)
                    continue
                }
                accepted[key] = value
                continue
            }
            // Typed in, so not among a row's choices: empty, or an address that can be used (#6846).
            if key == ChannelLogoAddress.key {
                if case .string(let text) = value, text.isEmpty || ChannelLogoAddress.template(text) != nil { accepted[key] = value }
                else { refused.insert(key) }
                continue
            }
            // The Music page's Edit Layout (#9128), outside the catalog too. Names it doesn't know are left out as it is read.
            if key == MusicHomeSection.orderKey || key == MusicHomeSection.hiddenKey || key == MusicBrowse.hiddenShelvesKey
                || key == MusicBrowse.shelfOrderKey || key == MusicLibraryOrder.key {
                if case .string = value { accepted[key] = value } else { refused.insert(key) }
                continue
            }
            if key == MusicBrowse.shelfStyleKey {
                if case .string(let raw) = value, MusicBrowse.ShelfStyle(rawValue: raw) != nil { accepted[key] = value }
                else { refused.insert(key) }
                continue
            }
            if discoverLayoutSwitches.contains(key) {
                if case .bool = value { accepted[key] = value } else { refused.insert(key) }
                continue
            }
            let json: JSONValue? = switch value {
            case .bool(let on): .bool(on)
            case .int(let number): .number(Double(number))
            case .double(let number): number.isFinite ? .number(number) : nil
            case .string(let text): .string(text)
            case .strings, .map: nil
            }
            guard let json, let setting = catalog.first(where: { $0.key == key }), Self.restorable(json, as: setting, decimal: backupSettings[key] == .double) else {
                refused.insert(key)
                continue
            }
            accepted[key] = value
        }
        return (accepted, refused)
    }

    /// Edit Layout's on/off switches: Douban's shelf, Autoplay Trailers (#6905), Auto Search Sources (#6742) and
    /// Show Starred Titles in Favorites (#6854, #8574). Each is taken only as on or off.
    static let discoverLayoutSwitches: Set<String> = [
        "discover.doubanShown", "discover.autoplayTrailers", "discover.autoSearchSources", "favorites.discoverMovies",
        "discover.doubanMoviesShown", "discover.doubanSeriesShown", "discover.doubanVarietyShown",
    ]

    private static func validSections(_ text: String, excluding fixed: DiscoverSection) -> Bool {
        if text.isEmpty { return true }
        var seen = Set<DiscoverSection>()
        for id in text.split(separator: ",", omittingEmptySubsequences: false) {
            guard let section = DiscoverSection(rawValue: String(id)), section != fixed, seen.insert(section).inserted else { return false }
        }
        return true
    }

    /// Whether a restored value is one the setting's row could hold here. Text (blocked words) is any text; a decimal
    /// setting (a speed, or a danmaku size the older slider left between the menu's choices) any number within its
    /// choices' span; anything else exactly one of the row's choices on this device and OS, or on/off.
    private static func restorable(_ value: JSONValue, as setting: AgentSetting, decimal: Bool) -> Bool {
        if setting.kind == .text { if case .string = value { return true }; return false }
        if decimal, setting.kind == .choice, case .number(let number) = value {
            let numbers = setting.choices().compactMap { choice -> Double? in if case .number(let n) = choice.value { n } else { nil } }
            guard let low = numbers.min(), let high = numbers.max() else { return false }
            return (low...high).contains(number)
        }
        guard let checked = try? setting.validate(value) else { return false }
        return AgentSetting.same(checked, value)
    }

    /// The open profile's library, through the objects the app shows.
    private var openLibrary: BackupLibrary {
        BackupLibrary(defaults: defaults, favorites: favorites, playlists: playlists, followedShows: followedShows,
                      followedTitles: followedTitles, history: playbackHistory, pinned: pinnedSources, hidden: hiddenSources,
                      search: searchSources, hiddenLive: hiddenLiveSources, order: sourceOrder,
                      watchNow: watchNowLayout, folders: sourceFolders, aliases: sourceAliases, pinnedTabs: pinnedTabs, tabLayout: tabLayout,
                      hiddenHistory: hiddenHistorySources, videoPlaylists: videoPlaylists)
    }

    /// Another profile's library, from what it saved.
    private func storedLibrary(_ profile: Profile) -> BackupLibrary {
        let library = Self.library(for: profile, base: baseDefaults)
        return BackupLibrary(defaults: library.defaults, playback: library.playback, history: library.history, legacy: baseDefaults,
                             database: library.favorites)
    }

    /// A backup of every profile and of the sources and servers added for the whole app. The libraries are read here, on
    /// the main actor; the script files off it.
    func makeBackup(device: String) async -> BackupDocument {
        var document = BackupDocument(device: device, appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        if usesProfiles {
            document.profiles = Profiles.shared.all.map { item in
                if item.id == profile.id { return openLibrary.snapshot(item, subscriptions: subscriptions) }
                let library = storedLibrary(item)
                return library.snapshot(item, subscriptions: BackupLibrary.savedSubscriptions(library.defaults))
            }
        } else {
            document.profiles = [openLibrary.snapshot(profile, subscriptions: subscriptions)]
        }
        document.settings = BackupSettings.read(.standard, keys: Self.backupSettings)
        document.settingsKeys = Self.backupSettings.keys.sorted()
        // The main profile's bookshelf (#7599), whichever is open.
        document.bookShelf = NovelStore.shared.backup(of: .main)
        // Comics are each profile's (#7714, #7700): the main profile's in the document's own fields, where every build
        // reads them (its sources below, with the other sources), each other profile's in its own entry.
        let manga = MangaStore.shared
        let mainComics = manga.backup(of: .main)
        document.comicFavorites = mainComics.favorites
        document.comicHistory = mainComics.history
        if usesProfiles {
            for index in document.profiles.indices {
                guard let item = Profiles.shared.all.first(where: { $0.id == document.profiles[index].id }), !item.isMain else { continue }
                document.profiles[index].bookShelf = NovelStore.shared.backup(of: Profiles.shared.novelStorage(for: item))
                document.profiles[index].comics = manga.backup(of: Profiles.shared.mangaStorage(for: item))
                document.profiles[index].livePlugins = ProfileLivePlugins(Profiles.shared.livePlugins(for: item))
            }
        }
        let mainSources = manga.sources(of: .main)
        return await Task.detached(priority: .utility) { [document] in
            var full = document
            await BackupSources.snapshot(into: &full, comics: mainSources)
            return full
        }.value
    }

    /// Restores a backup: each profile into the one with its id (the main profile is always here), else one with its name,
    /// else a new one; then the app's sources and servers. The open profile's new subscriptions load before it returns,
    /// from `copies` when the sending device had them. `signIns` go in before anything slow, so leaving halfway keeps them.
    func restoreBackup(_ document: BackupDocument, mode: BackupMode, signIns: [TransferSignIn] = [], copies: TransferCopies = TransferCopies(),
                       progress: RestoreProgress? = nil) async -> BackupReport {
        var report = BackupReport()
        Diagnostics.shared.record(.info, "backup", "restore mode=\(mode.rawValue) profiles=\(document.profiles.count) version=\(document.version) parts=\(document.parts?.count ?? -1)")
        // Copy from iPhone or iPad can leave parts out: those stay as they are here, even on Replace.
        let parts = document.includedParts
        if parts.contains(.settings) {
            // Only values a Settings row could hold; a refused one leaves this device's value, even on Replace. A backup from
            // before `settingsKeys` clears only the keys it could have held (#6342).
            let (settings, refused) = Self.restorableSettings(document.settings)
            if !refused.isEmpty { Diagnostics.shared.record(.warning, "backup", "restore skipped settings: \(refused.sorted().joined(separator: ","))") }
            let covered = (document.settingsKeys.map(Set.init) ?? Self.legacyBackupSettings).subtracting(refused)
            BackupSettings.write(settings, to: .standard, keys: Self.backupSettings, mode: mode, covered: covered)
            // The colour theme is read once into ColorThemes; the restored choice shows at once, not at the next launch.
            ColorThemes.shared.reloadChoice()
        }
        if parts.contains(.servers) { BackupSources.restoreServers(document.servers, mode: mode, report: &report) }
        if !signIns.isEmpty {
            // After the servers, which these may hold passwords for.
            let outcome = SignInTransfer.apply(signIns, mode: mode)
            report.signIns = outcome.added
            report.servers = max(0, report.servers - outcome.serverPasswords)
        }
        // Other profiles' own comics (#7714, #7700), restored once their libraries are.
        var profileComics: [(Profile, ProfileComics)] = []
        var profileLivePlugins: [(Profile, ProfileLivePlugins)] = []
        for backup in document.profiles {
            let target: Profile
            if !usesProfiles {
                // Tests and QA's isolated data hold one library.
                guard backup.id == Profile.mainID else { continue }
                target = profile
            } else if let match = Profiles.shared.all.first(where: { $0.id == backup.id })
                        ?? Profiles.shared.all.first(where: { !$0.isMain && !backup.name.isEmpty && $0.name == backup.name }) {
                target = match
            } else {
                target = Profiles.shared.add(named: backup.name)
            }
            if usesProfiles, !target.isMain, let comics = backup.comics { profileComics.append((target, comics)) }
            if usesProfiles, !target.isMain, parts.contains(.books), let books = backup.bookShelf {
                NovelStore.shared.restoreShelf(books, in: Profiles.shared.novelStorage(for: target), mode: mode)
            }
            if usesProfiles, !target.isMain, parts.contains(.liveSources), let plugins = backup.livePlugins { profileLivePlugins.append((target, plugins)) }
            report.subscriptions += backup.subscriptions.count
            report.favorites += backup.favorites.count + backup.musicCollections.count + backup.playlists.count
            report.history += backup.history.count
            if target.id == profile.id {
                replaceSubscriptions(with: openLibrary.restore(backup, subscriptions: subscriptions, mode: mode, parts: parts))
                // What the profile's preferences are now.
                autoPlayNext = defaults.object(forKey: "autoPlayNextEpisode") == nil || defaults.bool(forKey: "autoPlayNextEpisode")
                autoSwitchSource = defaults.bool(forKey: "autoSwitchSourceOnFailure")
                precacheNext = defaults.object(forKey: "precacheNextEpisode") == nil || defaults.bool(forKey: "precacheNextEpisode")
                precacheMinutes = StreamPrecache.minutes(defaults)
                precacheCapMegabytes = StreamPrecache.capMegabytes(defaults)
                precacheProgress = defaults.object(forKey: "precacheNextProgress") == nil ? StreamPrecache.defaultProgress : min(95, max(10, defaults.integer(forKey: "precacheNextProgress")))
                guideAddresses = defaults.dictionary(forKey: "liveGuideAddresses") as? [String: String] ?? [:]
                loadLaunchSection()
                launchRecommendationSourceID = defaults.string(forKey: RecommendationSource.launchKey)
            } else {
                let library = storedLibrary(target)
                let next = library.restore(backup, subscriptions: BackupLibrary.savedSubscriptions(library.defaults), mode: mode, parts: parts)
                BackupLibrary.saveSubscriptions(next, to: library.defaults)
            }
        }
        refreshOtherProfileExtras()
        // The main profile's bookshelf with where reading stopped (#2165, #7599), whichever is open.
        if parts.contains(.books) {
            NovelStore.shared.restoreShelf(document.bookShelf, in: .main, mode: mode)
            report.books = document.bookCount
        }
        // Comics are each profile's (#7714, #7700): the document's own are the main profile's, whichever is open.
        let manga = MangaStore.shared
        await manga.restore(document.mainComics, into: .main, mode: mode, parts: parts.intersection([.comics]), report: &report)
        var comicSources = 0
        for (target, comics) in profileComics {
            await manga.restore(comics, into: Profiles.shared.mangaStorage(for: target), mode: mode,
                                parts: parts.intersection([.comics, .comicSources]), report: &report, progress: progress, after: comicSources)
            comicSources += comics.sources.count
        }
        if parts.contains(.comics) { report.comics = document.summary.comics }
        // Other profiles' live plugins (#10320); the main profile's follow with the other sources.
        var livePluginsDone = 0
        for (target, plugins) in profileLivePlugins {
            await BackupSources.restoreLivePlugins(plugins, into: Profiles.shared.livePlugins(for: target), mode: mode,
                                                   report: &report, progress: progress, after: livePluginsDone)
            livePluginsDone += plugins.plugins.count
        }
        if parts.contains(.subscriptions) { await loadRestored(document, copies: copies, report: &report, progress: progress) }
        await BackupSources.restore(document, mode: mode, report: &report, comics: manga.sources(of: .main), copies: copies, progress: progress)
        Diagnostics.shared.record(.info, "backup", "restored sources=\(report.sources) failed=\(report.failed.count) waiting=\(report.waiting.count) copies=\(copies.count)")
        if !report.waiting.isEmpty {
            // What didn't answer in time gets another try once the page is done.
            Task {
                await restoreSubscriptionWhenIdle()
                await NovelSources.shared.downloadMissing(after: 0)
            }
        }
        return report
    }

    /// Loads the open profile's restored subscriptions: from the sending device's copies, then the rest from their
    /// addresses, each with `BackupSources.downloadLimit`. One that doesn't answer stays in the list and is named.
    private func loadRestored(_ document: BackupDocument, copies: TransferCopies, report: inout BackupReport, progress: RestoreProgress?) async {
        var kept = false
        for entry in subscriptions where entry.enabled && documents[entry.address] == nil {
            guard let copy = copies.subscription(entry.address) else { continue }
            keep(copy, for: entry)
            kept = true
        }
        if kept { rebuildSubscription(resetting: false) }
        let enabled = subscriptions.filter(\.enabled)
        let loaded = enabled.filter { documents[$0.address] != nil }.count
        progress?.expect(.subscriptions, enabled.count)
        progress?.reach(.subscriptions, loaded)
        await restoreSubscription(limit: BackupSources.downloadLimit) { progress?.reach(.subscriptions, loaded + $0) }
        let restored = Set(document.profiles.flatMap(\.subscriptions).map(\.address))
        report.waiting += subscriptions.filter { $0.enabled && restored.contains($0.address) && documents[$0.address] == nil }.map(\.title)
    }

    /// The open profile's subscription list after a restore: the ones it no longer lists go with their copies, as when
    /// another device removes them.
    private func replaceSubscriptions(with next: [SubscriptionEntry]) {
        guard next != subscriptions else { return }
        let kept = Set(next.map(\.address))
        for entry in subscriptions where !kept.contains(entry.address) {
            documents[entry.address] = nil; subscriptionErrors[entry.address] = nil
            try? FileManager.default.removeItem(at: file(for: entry))
            removeImportedFile(entry.address)
        }
        subscriptions = next
        saveSubscriptionList()
        rebuildSubscription()
    }

    /// Every subscription address that can be typed in again elsewhere, with its name (#3020): video subscriptions, and
    /// the book, comic, music and live plugin lists Add Subscription also takes. Imported files have no address to share.
    var subscriptionListItems: [SubscriptionList.Item] {
        func web(_ address: String) -> Bool { ["http", "https"].contains(URL(string: address)?.scheme?.lowercased() ?? "") }
        var items = subscriptions.filter { web($0.address) }.map { SubscriptionList.Item(name: $0.name, address: $0.address) }
        items += NovelStore.shared.lists.map { SubscriptionList.Item(name: $0.name ?? "", address: $0.address.absoluteString) }
        items += MangaSources.shared.namedRepositories.map {
            SubscriptionList.Item(name: $0.name ?? "", address: $0.address.absoluteString)
        }
        items += lxSources.compactMap { source in source.origin.map { SubscriptionList.Item(name: source.info.name, address: $0.absoluteString) } }
        items += LivePlugins.shared.sources.map { SubscriptionList.Item(name: $0.name, address: $0.url.absoluteString) }
        var seen = Set<String>()
        return items.filter { web($0.address) && seen.insert($0.address).inserted }
    }

    /// Adds each address of a pasted or opened list that isn't here yet, as Add Subscription would. Returns how many were
    /// added and the addresses that failed.
    func importSubscriptionList(_ items: [SubscriptionList.Item], progress: (Int) -> Void) async -> (added: Int, failed: [String]) {
        var known = Set(subscriptionListItems.map(\.address) + subscriptions.map(\.address))
        var added = 0, failed: [String] = []
        for (index, item) in items.enumerated() {
            progress(index)
            guard !known.contains(item.address) else { continue }
            // A directory can list the same address twice. Remember it before the next item, or the
            // second copy is imported again and counted as another added subscription.
            known.insert(item.address)
            await importSubscription(address: item.address, name: item.name)
            if importError == nil { added += 1 } else { failed.append(item.name.isEmpty ? item.address : item.name) }
        }
        importError = nil
        return (added, failed)
    }

    /// Shows every enabled subscription that has a copy, merged in list order.
    private func rebuildSubscription(resetting: Bool = true) {
        if resetting { searchModel.reset(); recommendationModel.reset() }
        let enabled = subscriptions.filter(\.enabled).compactMap { entry in
            documents[entry.address]?.filtered(sites: entry.sitesEnabled, live: entry.liveEnabled)
        }
        LentSubscriptions.shared.own(enabled.map(\.origin))
        // Only an explicitly enabled subscription may supply service metadata. Ignore the old automatic cache.
        CloudSources.current = enabled.first(where: CloudSources.accepts)
        // Sources under the viewer's own names (#7202), so every place that names one says it.
        subscription = Subscription.merge(enabled)?.withCloudFiles().withLivePlugins().withAliases(sourceAliases)
        HostRedirects.shared.update(subscription?.hostRedirects ?? [])
        EncryptedDNS.shared.update(subscription?.dohProviders ?? [])
        refreshOtherProfileExtras()
        if let subscription {
            scheduleDownloadProgressBackfill()
            Self.registerPlugins(subscription)
            hiddenSources.restoreBuiltIns(subscription.sites, origin: subscription.origin)
            hiddenSources.restoreAutoHidden(subscription.sites, origin: subscription.origin, health: .shared)
            #if os(iOS) || os(tvOS)
            // Converts the visible JAR sources' likely classes while the app sits idle (issue #274).
            let visible = subscription.sites.filter { !hiddenSources.contains($0, origin: subscription.origin) }
            let origin = subscription.origin, spider = subscription.spiderURL
            Task { await PluginConversionAhead.shared.schedule(sites: visible, origin: origin, spider: spider) }
            // Opens the source watched last before the viewer goes back to it (#3796).
            if let entry = playbackHistory.entries.first, let client = historyClient(entry) { PluginWarmUp.start(client) }
            #endif
        }
    }
    /// Older downloads only had the last episode in Continue Watching: keep that position before the viewer moves
    /// on to another episode and the show-level entry is replaced. It walks every finished download, so it runs
    /// just after the merge that first needs it — once per profile — not inside every `rebuildSubscription`,
    /// including the one on the launch path, where it also forced the download index to load synchronously.
    private func scheduleDownloadProgressBackfill() {
        guard downloadBackfill == nil, downloadBackfillDoneFor != profile.id else { return }
        let owner = profile.id
        downloadBackfill = Task { [weak self] in
            guard let self else { return }
            downloadBackfill = nil
            guard profile.id == owner else { scheduleDownloadProgressBackfill(); return }
            DownloadLibrary.shared.wake()
            for item in DownloadLibrary.shared.items where item.status == .completed && item.watchProgress?[owner] == nil {
                if let progress = cachedProgress(item) {
                    DownloadLibrary.shared.recordPlayback(id: item.id, profile: owner, position: progress.position,
                                                          duration: progress.duration, now: progress.updatedAt)
                }
            }
            downloadBackfillDoneFor = owner
        }
    }
    /// A source renamed here or on another device shows under its new name at once.
    private func watchSourceAliases() {
        sourceAliases.onUpdate = { [weak self] in self?.rebuildSubscription(resetting: false) }
    }
    private func refreshCloudFilesSources() {
        guard let subscription, subscription.sites.filter(\.isCloudFiles) != CloudFilesSource.sites() else { return }
        rebuildSubscription()
    }
    /// `scope` keeps the search to one subscription (#10843); without it every source is asked.
    func searchVideos(_ title: String, within scope: SubscriptionSearchScope? = nil, preferredYear: Int? = nil) {
        guard let config = subscription else { return }
        let keyword = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        rememberVideoSearch(keyword)
        searchModel.limit(to: scope)
        searchModel.search(keyword, config: config, preferredYear: preferredYear) { [weak self] site in
            self?.leftOutOfSearch(site, origin: config.origin) ?? false
        }
        // Remember where this search came from so Global Search's edge swipe can go back (#3242).
        if section != .search { sectionBeforeSearch = section }
        videoSearches += 1
        section = .search
    }
    /// Global Search with its field, for a button on another page; Back returns to `origin` (#2830).
    func openSearch(from origin: AppSection) {
        // Asked for Global Search itself, so an earlier search's one subscription doesn't carry over.
        if searchModel.scope != nil { searchModel.reset() }
        sectionBeforeSearch = origin
        videoSearches += 1
        section = .search
    }
    /// Adds a video search to Recent Searches. Global Search's list is its own; a source's
    /// own search is kept on that source's page (#9380), not added to Global Search's.
    /// Incognito (#3021): searched, but not added.
    func rememberVideoSearch(_ text: String, site: (origin: URL, key: String)? = nil) {
        // A source covered on its own keeps its own searches unremembered too; Global Search has no one source.
        guard site.map({ Incognito.remembers(.video, origin: $0.origin, sourceKey: $0.key) }) ?? Incognito.remembers
        else { return }
        let key = site.map { SearchHistory.siteKey(origin: $0.origin, siteKey: $0.key) } ?? "videoSearchHistory"
        let old = SearchHistory.decode(defaults.data(forKey: key) ?? Data())
        defaults.set(SearchHistory.encode(SearchHistory.adding(text, to: old)), forKey: key)
    }
    func toggleFavorite(_ channel: Channel) {
        // A friend's channel goes with the room; only taking a like back is left.
        guard !WatchTogether.shared.isLent(channel) || isFavorite(channel) else { return }
        favorites.toggle(.live(channel))
    }
    func isFavorite(_ channel: Channel) -> Bool { favorites.contains(.live(channel)) }

    func catalogClient(for video: FavoriteVideo) -> CatalogClient? {
        guard let config = subscription else { return nil }
        var site = config.sites.first(where: { $0.origin(or: config.origin) == video.origin && $0.sourceKey == video.sourceKey })
        if site == nil {
            // Favorites keep the address they were saved under (#2064, #9821): a redirected subscription or another
            // device's copy can still hold the same source by key and name, as `site(forHistory:)` resolves it.
            let same = config.sites.filter { $0.sourceKey == video.sourceKey && ($0.name == video.sourceName || $0.ownName == video.sourceName) }
            if same.count == 1 { site = same[0] }
        }
        guard let site else {
            // At the address the favorite has, so its page knows it as that favorite (`visibleFavorites`).
            guard config.sites.contains(where: { $0.isCloudFiles && $0.sourceKey == video.sourceKey }) else { return nil }
            return CloudFilesSource.drive(sourceKey: video.sourceKey).map { CloudFilesSource.client($0, origin: video.origin) }
        }
        return CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL)
    }
    /// A saved title whose source is gone (#8305, #6170): instead of dead-ending with an error, search the
    /// current sources by the saved title and let the viewer pick one, as a watched title whose source is
    /// gone already does (#3410). Not auto-opening the first match: it might be a different work of the same
    /// name. The old error is only kept when there is nothing to search for, or no subscription to search.
    func searchMissingFavoriteSource(_ title: String) {
        if subscription != nil, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchVideos(title)
        } else {
            error = L10n.text("This favorite's source is no longer in the current subscription. Restore that subscription to open it.")
        }
    }

    func play(_ episode: FavoriteEpisode) {
        guard catalogClient(for: episode.video) != nil else { searchMissingFavoriteSource(episode.video.videoName); return }
        let position = episode.resumePosition(in: playbackHistory.entries)
        resume(PlaybackHistoryEntry(context: episode.historyContext(), position: position, duration: 0, updatedAt: Date()))
    }

    func play(_ file: FavoriteCloudFile) {
        // Folder favorites are navigation targets, never media or playback history.
        guard file.isFolder != true else { return }
        guard let drive = CloudFiles.drive(key: file.driveKey) else {
            error = L10n.text("This file's drive is no longer in Cloud Files.")
            return
        }
        let cloud = file.cloudFile
        playFile(cloud, in: CloudFilesFolder(drive: drive, id: file.folderID, name: file.folderName, files: [cloud]))
        // A song plays in the music player (#7896), which says itself when the file is gone.
        guard !MusicCloudFiles.isSong(cloud, in: drive), let channel = playing else { return }
        let position = playbackHistory.entries.first { $0.context.episodeID == file.fileID && $0.context.episodeFlag == file.driveKey }?.position
        Task { [weak self] in
            guard let files = try? await CloudFiles.list(drive, folder: file.folderID), let self else { return }
            if CloudFiles.isGone(file.fileID, from: files) { self.cloudFileGone(channel, name: file.fileName, stoppedAt: position) }
        }
    }

    /// A saved Cloud Files file whose folder no longer holds it (#5464, #7767): the player is closed with a message
    /// naming the file and where it stopped, in place of a generic playback error. Checked beside playback, from a
    /// listing that runs anyway, so a file that is still there starts exactly as fast as before.
    fileprivate func cloudFileGone(_ channel: Channel, name: String, stoppedAt position: Double?) {
        guard playing == channel else { return }
        Diagnostics.shared.record(.info, "files", "saved file gone from its folder")
        playing = nil
        error = CloudFiles.goneMessage(name, stoppedAt: position)
    }

    /// The Watch Now source row: pinned, then built-in, then the Telegram group, then the sources
    /// page's subscription order. Telegram channels ride with their group rather than the built-ins,
    /// so the row reads the way the sources page does. With the viewer's own order on (Arrange Sources), that order
    /// wins for the whole row (#4255).
    func recommendationSites(_ config: Subscription) -> [Site] {
        let stamp = currentSiteListStamp()
        if stamp == siteListStamp, let cached = recommendationCache { return cached }
        let leading = automaticSites(config)
        let pinned = leading.filter { pinnedSources.contains($0, origin: config.origin) }
        let builtIn = leading.filter { $0.isBuiltIn && !$0.isTelegram && !pinnedSources.contains($0, origin: config.origin) }
        let groups = sourceGroups(includeHidden: false)
        let order = sourceOrder, origin = config.origin
        let result = SourceGroups.homeRow(pinned: pinned, builtIn: builtIn, groups: groups,
                                          arrange: order.enabled ? { order.arrange($0, origin: origin) } : nil)
        rememberSiteLists(stamp)
        recommendationCache = result
        return result
    }

    /// The sources to show, in the viewer's own order while it is on.
    func orderedSites(_ config: Subscription) -> [Site] {
        let stamp = currentSiteListStamp()
        if stamp == siteListStamp, let cached = orderedCache { return cached }
        let sites = automaticSites(config)
        let arranged = sourceOrder.enabled ? sourceOrder.arrange(sites, origin: config.origin) : sites
        rememberSiteLists(stamp)
        orderedCache = arranged
        return arranged
    }

    /// The order the app picks: built-in sources, then `SourceStrategy`'s, with pinned sources first. Hidden sources stay out.
    func automaticSites(_ config: Subscription) -> [Site] {
        let stamp = currentSiteListStamp()
        if stamp == siteListStamp, let cached = automaticCache { return cached }
        let sites = SourceLists.browsable(config.sites, jarURL: config.spiderURL) { hiddenSources.contains($0, origin: config.origin) }
        let arranged = pinnedSources.arrange(sites.filter(\.isBuiltIn) + sites.filter { !$0.isBuiltIn }, origin: config.origin)
        rememberSiteLists(stamp)
        automaticCache = arranged
        return arranged
    }

    /// Drops cached rows when their inputs changed. Each list fills itself, so a caller that only needs one does not build the others.
    private func rememberSiteLists(_ stamp: String) {
        guard stamp != siteListStamp else { return }
        siteListStamp = stamp
        automaticCache = nil
        orderedCache = nil
        recommendationCache = nil
        groupsCache = [:]
    }

    /// Turns the viewer's own source order on or off. The first time, it starts from the order on
    /// screen, so nothing jumps.
    func setCustomSourceOrder(_ enabled: Bool) {
        if enabled, sourceOrder.isEmpty, let config = subscription { sourceOrder.save(automaticSites(config), origin: config.origin) }
        sourceOrder.enabled = enabled
    }

    /// Moves a source within the viewer's order; `offset` is a position in `orderedSites`, as `move(fromOffsets:toOffset:)` takes it.
    func moveSource(_ site: Site, to offset: Int) {
        guard let config = subscription else { return }
        var sites = orderedSites(config)
        guard let index = sites.firstIndex(where: { $0.id == site.id }) else { return }
        sites.move(fromOffsets: [index], toOffset: max(0, min(offset, sites.count)))
        sourceOrder.save(sites, origin: config.origin)
    }

    /// A source a search doesn't ask: hidden, or left out of search only (`SearchSources`).
    func leftOutOfSearch(_ site: Site, origin: URL) -> Bool {
        hiddenSources.contains(site, origin: origin) || !searchSources.includes(site, origin: origin)
    }

    /// The scope for searching only the subscription whose page `group` is, when it has a source to ask.
    func searchScope(ofGroup group: String) -> SubscriptionSearchScope? {
        guard let config = subscription, let entry = subscriptions.first(where: { $0.address == group }),
              let origin = documents[group]?.origin else { return nil }
        let scope = SubscriptionSearchScope(origin: origin, title: entry.title)
        let asks = config.sites.contains { scope.contains($0) && $0.searchable && $0.canBrowse(jarURL: config.spiderURL) && !leftOutOfSearch($0, origin: config.origin) }
        return asks ? scope : nil
    }

    // Resolve all folders once per merge or membership change, even when all subscriptions are off.
    @ObservationIgnored private var folderCache: (subscription: Int, folders: Int, documents: Int, keys: [String: Set<String>])?

    func sourceFolderKeys(_ id: String) -> Set<String> {
        if let cache = folderCache, cache.subscription == subscriptionRevision, cache.folders == sourceFolders.revision,
           cache.documents == documentsRevision {
            return cache.keys[id] ?? []
        }
        let keys = SourceFolders.memberKeys(in: sourceFolders.folders, merged: subscription, entries: subscriptions, documents: documents)
        folderCache = (subscriptionRevision, sourceFolders.revision, documentsRevision, keys)
        return keys[id] ?? []
    }

    func sourceCount(in group: SourceGroup) -> Int {
        group.folderID.map { sourceFolderKeys($0).count } ?? group.sites.count
    }

    /// The sources page's sections: pinned, built-in, then one per subscription.
    func sourceGroups(includeHidden: Bool) -> [SourceGroup] {
        let stamp = currentSiteListStamp()
        if stamp == siteListStamp, let cached = groupsCache[includeHidden] { return cached }
        guard let config = subscription else { return [] }
        let pins = pinnedSources.arrange(config.sites, origin: config.origin).filter { pinnedSources.contains($0, origin: config.origin) }
        var groups = SourceGroups.make(entries: subscriptions, documents: documents, builtIns: config.sites.filter(\.isBuiltIn), builtInOrigin: config.origin, mergedSites: config.sites, pinOrder: pins, userHidden: { hiddenSources.contains($0, origin: config.origin) }, includeHidden: includeHidden, jarURL: config.spiderURL,
                                        folders: sourceFolders.folders, folderKey: { SourceFolders.key($0, origin: config.origin) })
        // The viewer's own order, while it is on, orders the sources inside each group too, but the Pinned
        // group, which stays in pin order for its menu's moves (#6029).
        if sourceOrder.enabled { groups = sourceOrder.arrange(groups, origin: config.origin) }
        rememberSiteLists(stamp)
        groupsCache[includeHidden] = groups
        return groups
    }

    @ObservationIgnored private var recentGroupsCache: (stamp: String, history: HistoryStamp, groups: [SourceGroup])?

    /// The groups the Sources page lists: with Recently Watched First on (#10932), each group's latest watched sources
    /// lead. Only that page: the source Watch Now opens on and the order of searches stay as they are.
    func listedSourceGroups() -> [SourceGroup] {
        let groups = sourceGroups(includeHidden: false)
        guard sourceOrder.recentFirst, !sourceOrder.enabled, let config = subscription else { return groups }
        let stamp = currentSiteListStamp()
        let history = HistoryStamp(history: playbackHistory.revision,
                                   hidden: hiddenSources.revision, historyHidden: hiddenHistorySources.revision,
                                   subscription: subscriptionRevision, mergesSources: false)
        if let cached = recentGroupsCache, cached.stamp == stamp, cached.history == history { return cached.groups }
        let arranged = RecentSourceOrder(unmergedHistory).arrange(groups, origin: config.origin)
        recentGroupsCache = (stamp, history, arranged)
        return arranged
    }

    func catalogChannel(_ resolved: Channel, video: Video, episode: Episode, client: CatalogClient,
                        resumePosition: Double? = nil) -> Channel {
        let saved = DownloadLibrary.shared.item(for: DownloadSource(site: client.site, videoID: video.id, episode: episode))
        let position = resumePosition ?? saved.flatMap { cachedProgress($0)?.resumePosition }
        let channel = episodeChannel(resolved, video: video, episode: episode, client: client, resumePosition: position)
        // A friend's source keeps its own subscription's parse services.
        let parses = LentSubscriptions.shared.contains(client.origin) ? client.parses : subscription?.parseServices ?? client.parses
        remember(video, client: client.with(parses: parses), for: channel)
        return channel
    }

    /// The channel that plays `episode`, without making its video the one playing.
    private func episodeChannel(_ resolved: Channel, video: Video, episode: Episode, client: CatalogClient,
                                resumePosition: Double? = nil) -> Channel {
        let context = PlaybackHistoryContext(origin: client.origin, site: client.site, video: video, episode: episode)
        var channel = Channel(name: context.displayName, group: resolved.group, url: resolved.url,
                              logo: resolved.logo, headers: resolved.headers, skipScope: context.id,
                              historyContext: context, resumePosition: resumePosition, subtitles: resolved.subtitles, skips: resolved.skips,
                              bilibiliPart: client.site.isBilibili ? BilibiliAPI.Part(address: episode.address) : nil)
        channel.qualities = resolved.qualities
        channel.quality = resolved.quality
        return channel
    }

    /// The video and its episode list, for the player's episode buttons and the next episode.
    private func remember(_ video: Video, client: CatalogClient, for channel: Channel) {
        guard let context = channel.historyContext else { return }
        // Encoded and written off the main thread (#3784): a long episode list is a large file.
        let ticket = MediaCache.shared.ticket(), scope = context.id
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(video) {
                MediaCache.shared.store(data, for: "detail", kind: .catalog, scope: scope, ttl: 6 * 3600, ticket: ticket)
            }
        }
        // The Episodes menu's short labels (#318): kept from the episode before on the same video, else worked out off the
        // main thread.
        let kept = playbackCatalog.flatMap { $0.video == video ? $0 : nil }
        playbackCatalog = PlaybackCatalog(video: video, client: client, scope: context.id,
                                          linesNamedAfterFirstEpisode: kept?.linesNamedAfterFirstEpisode
                                              ?? EpisodePlaylist(video.episodes).linesNamedAfterFirstEpisode(videoName: video.name),
                                          labels: kept?.labels ?? [:], details: kept?.details ?? [:])
        guard kept == nil else { return }
        let episodes = video.episodes
        Task { [weak self] in
            let (labels, details) = await Task.detached(priority: .utility) {
                let labels = EpisodeLabels.labels(episodes)
                return (labels, EpisodeFileInfo.details(episodes, labels: labels))
            }.value
            // Still this video, though maybe the next episode by now.
            guard let self, !labels.isEmpty || !details.isEmpty, self.playbackCatalog?.video == video else { return }
            self.playbackCatalog?.labels = labels
            self.playbackCatalog?.details = details
        }
    }

    /// The next episode's stream, resolved ahead so the player can queue it behind this one; nil when
    /// auto-play is off, there is no next episode, or the source can't resolve it now.
    func upcomingEpisode(after channel: Channel) async -> Channel? {
        await upcomingEpisode(after: channel) { [weak self] in self?.playing == $0 }
    }

    /// `isCurrent` says whether `channel` still plays: a video floating in Picture in Picture plays with no `playing`.
    func upcomingEpisode(after channel: Channel, isCurrent: (Channel) -> Bool) async -> Channel? {
        // Only while `channel` still plays: once the queue moves on, this was asked about the one before.
        if CloudFiles.isFile(channel.url) || channel.url.scheme == DownloadLibrary.scheme {
            return autoPlayNext && isCurrent(channel) ? nextFile(after: channel) : nil
        }
        guard autoPlayNext, let catalog = catalog(for: channel), let next = nextEpisode(after: channel) else { return nil }
        do {
            let resolved: Channel
            if let ahead = await nextAhead(for: next) { resolved = ahead } else { resolved = await precached(try await catalog.client.playback(next)) }
            guard !Task.isCancelled, isCurrent(channel) else { return nil }
            return episodeChannel(resolved, video: catalog.video, episode: next, client: catalog.client)
        } catch {
            if !(error is CancellationError) { Diagnostics.shared.failure("catalog", "upcoming episode \(catalog.client.reportContext) flag=\(next.flag)", error) }
            return nil
        }
    }

    /// The episode `channel` plays, resolved again by its source: a fresh link for one that expired while it played
    /// (`LinkRenewal`). Nil for anything but a catalog episode, or when the source answers nothing.
    func renewedChannel(for channel: Channel) async -> Channel? {
        guard let context = channel.historyContext, let catalog = catalog(for: channel),
              let episode = catalog.video.episodes.first(where: { $0.id == context.episodeID && $0.flag == context.episodeFlag })
                ?? catalog.video.episodes.first(where: { $0.id == context.episodeID })
                ?? context.episode(in: catalog.video.episodes) else { return nil }
        do {
            let renewed = try await catalog.client.playback(episode)
            // The episode list can be one read while the plugin's own local server listened on another port (saved
            // details, a relaunch): the id then names a port nothing listens on (#5856, #5894). Read the list again,
            // and keep it for the episode buttons and the other lines too.
            guard await PlaybackFailure.loopbackPortRefuses(renewed.url),
                  let fresh = try? await catalog.client.detail(catalog.video.id),
                  let refreshed = context.episode(in: fresh.episodes) else { return renewed }
            let again = try await catalog.client.playback(refreshed)
            if self.catalog(for: channel) != nil { remember(fresh, client: catalog.client, for: channel) }
            Diagnostics.shared.record(.info, "catalog", "renew \(catalog.client.reportContext) details named a dead loopback port; read again")
            return again
        }
        catch {
            if !(error is CancellationError) { Diagnostics.shared.failure("catalog", "renew episode \(catalog.client.reportContext) flag=\(episode.flag)", error) }
            return nil
        }
    }

    /// The episode `channel` plays, resolved from a detail list read afresh (`PlaybackDetailRefresh`). For plugin
    /// sources (types 3 and 4) the cached list can name links bound to a share token the plugin has since replaced;
    /// reading the list again gives links bound to the token it holds now, replaces the cached list and the episode
    /// menu's copy, and clears the old list so opening the title page again reads it too. Nil for other sources, or
    /// when the source answers nothing.
    func refreshedDetailChannel(for channel: Channel) async -> Channel? {
        guard let context = channel.historyContext, let catalog = catalog(for: channel),
              catalog.client.site.type == 3 || catalog.client.site.type == 4 else { return nil }
        // Drop the cached list first, so a later visit to the title page reads it again even when this fails.
        MediaCache.shared.remove(kind: .catalog, scope: context.id)
        do {
            let fresh = try await catalog.client.detail(catalog.video.id, cached: false)
            guard let episode = context.episode(in: fresh.episodes) else {
                Diagnostics.shared.record(.warning, "catalog", "refresh detail \(catalog.client.reportContext) flag=\(context.episodeFlag): episode not listed")
                return nil
            }
            let resolved = try await catalog.client.playback(episode)
            if self.catalog(for: channel) != nil { remember(fresh, client: catalog.client, for: channel) }
            Diagnostics.shared.record(.warning, "catalog", "refresh detail \(catalog.client.reportContext) flag=\(episode.flag): link read again")
            return episodeChannel(resolved, video: fresh, episode: episode, client: catalog.client)
        } catch {
            if !(error is CancellationError) { Diagnostics.shared.failure("catalog", "refresh detail \(catalog.client.reportContext) flag=\(context.episodeFlag)", error) }
            return nil
        }
    }

    /// Starts the plugin behind the episode `channel` plays afresh (`CatalogClient.restartPlugin`). False when there is
    /// nothing to restart.
    func restartPlugin(for channel: Channel) async -> Bool {
        guard channel.historyContext != nil, let catalog = catalog(for: channel) else { return false }
        return await catalog.client.restartPlugin()
    }

    /// Resolves the episode after `channel` while it plays, when it lasts `nextAheadLength` or less, once per episode.
    func resolveNextAhead(after channel: Channel, duration: Double) {
        guard duration > 0, duration <= Self.nextAheadLength, playing == channel,
              let catalog = catalog(for: channel), let next = nextEpisode(after: channel) else { return }
        if nextAheadTask?.episode == next { return }
        if let ahead = nextAhead, ahead.episode == next, Date().timeIntervalSince(ahead.at) < Self.nextAheadLifetime { return }
        nextAheadTask?.task.cancel()
        let task = Task { [weak self] in
            do {
                let resolved = try await catalog.client.playback(next)
                guard !Task.isCancelled, let self else { return }
                self.nextAhead = (next, resolved, Date())
                Diagnostics.shared.record(.info, "catalog", "next episode resolved ahead flag=\(next.flag)")
            } catch {
                if !(error is CancellationError) {
                    Diagnostics.shared.record(.warning, "catalog", "next episode not resolved ahead \(Diagnostics.describe(error))")
                }
            }
            if self?.nextAheadTask?.episode == next { self?.nextAheadTask = nil }
        }
        nextAheadTask = (next, task)
    }

    /// Playback past the chosen progress — or, when Skip Intro / Outro is on and the episode has an outro, `outroLead`
    /// before the outro starts, if that comes first (#4166) — resolves the next episode — the queue and Next use it too,
    /// only earlier than the end of the episode — and begins fetching its beginning (`StreamPrecache.nextEpisodeStart`).
    /// `skip`: the playing title's intro and outro settings, which decide when fetching starts.
    /// `bytesPerSecond`: what the episode playing reads per second, which sizes the next one's prefix (`precacheMinutes`).
    /// Short episodes also warm the first seconds for manual Next, even with auto-play off. Once the full
    /// prefix is due it takes priority, so a single check never starts two fetches.
    func precacheNextAhead(after channel: Channel, position: Double, duration: Double, skip: EpisodeSkipSettings, bytesPerSecond: Double? = nil) {
        // Not again while this episode plays: each try would put its sign-in code over the picture.
        guard precacheNext, playing == channel, precacheNeedsSignIn != channel, duration > 0, position.isFinite else { return }
        let full = autoPlayNext && StreamPrecache.shouldWarmNext(position: position, duration: duration, skip: skip, progressPercent: precacheProgress)
        let early = !full && duration <= Self.nextAheadLength && MusicNetworkPath.shared.allowsEarlyPrecache
        guard full || early,
              let catalog = catalog(for: channel), let next = nextEpisode(after: channel) else { return }
        // Once per episode, renewed with its resolution while the episode plays on. A paused player asks nothing:
        // it re-resolved and fetched the whole prefix again every five minutes while it sat there. An early few
        // seconds don't stand in for the fuller prefix: that one is still fetched at the chosen progress.
        if let precacheFor, precacheFor.episode == next, early || !precacheFor.early,
           Date().timeIntervalSince(precacheFor.at) < Self.nextAheadLifetime || position < precacheFor.position + 60 { return }
        if nextAheadTask?.episode == next { return }   // already resolving; it is fetched on a later tick
        // Let the early copy finish before asking for more. A playlist needs no second fetch.
        let previous = precacheTask
        if precacheFor?.episode != next { previous?.cancel() }
        precacheFor = (next, Date(), position, early)
        // Keep the same ownership when an early copy is enlarged for this same next episode.
        let progressOwner = precacheProgressID(after: channel) ?? UUID()
        precacheProgressOwner = PrecacheProgressOwner(id: progressOwner, origin: importOrigin, channel: channel, next: next)
        precacheTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, playing == channel, precacheNext,
                  !early || MusicNetworkPath.shared.allowsEarlyPrecache else { return }
            let started = Date()
            do {
                let resolved: Channel
                if let ahead = nextAhead, ahead.episode == next, Date().timeIntervalSince(ahead.at) < Self.nextAheadLifetime {
                    resolved = ahead.resolved
                } else {
                    resolved = try await catalog.client.playback(next)
                    guard playing == channel, !Task.isCancelled else { return }
                    // Held for the queue and Next, which asked the source only near the end before.
                    if nextAhead?.episode != next { nextAhead = (next, resolved, Date()) }
                }
                guard precacheNext, !early || MusicNetworkPath.shared.allowsEarlyPrecache else { return }
                await StreamPrecache.shared.warm(resolved.url, headers: resolved.headers,
                                                megabytes: early ? StreamPrecache.megabytes(seconds: 5, bytesPerSecond: bytesPerSecond,
                                                                                            capMegabytes: precacheCapMegabytes)
                                                                 : StreamPrecache.megabytes(minutes: precacheMinutes, bytesPerSecond: bytesPerSecond,
                                                                                            capMegabytes: precacheCapMegabytes),
                                                progressOwner: progressOwner, findsDrive: true)
                if early {
                    Diagnostics.shared.record(.info, "catalog", "next episode first seconds precached flag=\(next.flag)")
                } else {
                    let start = StreamPrecache.nextEpisodeStart(in: duration, skip: skip, progressPercent: precacheProgress) ?? 0
                    Diagnostics.shared.record(.info, "catalog", "next episode precached at \(Int(position))s (start \(Int(start))s) flag=\(next.flag)")
                }
            } catch {
                // `precacheFor` stays: a source that fails the next episode is asked again after `nextAheadLifetime` and
                // another minute played, as a resolved one is, not on every 5-second tick, which sent it 12 requests a
                // minute for the rest of the episode. Next and the end of the episode ask the source again anyway.
                if let asked = PluginSignIn.shared.unansweredSince, asked >= started { precacheNeedsSignIn = channel }
                if !(error is CancellationError) { Diagnostics.shared.record(.warning, "catalog", "next episode not precached \(Diagnostics.describe(error))") }
            }
        }
    }

    /// The stream resolved ahead for `episode`, waiting for one still on its way; nil when there is none, or it is too
    /// old to trust. It is handed out once: when its address then fails (a video server refusing it with HTTP 403),
    /// the end of the episode, Next or the episode list asks the source again instead of getting the same address (#1413).
    private func nextAhead(for episode: Episode) async -> Channel? {
        if let pending = nextAheadTask, pending.episode == episode { await pending.task.value }
        guard let ahead = nextAhead, ahead.episode == episode, Date().timeIntervalSince(ahead.at) < Self.nextAheadLifetime else { return nil }
        nextAhead = nil
        return await precached(ahead.resolved)
    }

    /// `resolved` starting from its precached copy when the beginning of that very address was fetched while the
    /// last episode played: the copy answers at once and passes the rest of the stream through from the source. The
    /// address is matched, so a resolution asked again once `nextAheadLifetime` lapsed finds the copy too when the
    /// source gives the same link (#3998); a signed link that changed is played from the source, as it was.
    private func precached(_ resolved: Channel) async -> Channel {
        guard precacheNext, let local = await StreamPrecache.shared.served(resolved.url), local != resolved.url else { return resolved }
        let qualities = resolved.qualities, quality = resolved.quality
        var started = Channel(name: resolved.name, group: resolved.group, url: local, logo: resolved.logo, headers: [:],
                              skipScope: resolved.skipScope, historyContext: resolved.historyContext,
                              resumePosition: resolved.resumePosition, subtitles: resolved.subtitles,
                              skips: resolved.skips, bilibiliPart: resolved.bilibiliPart)
        started.qualities = qualities; started.quality = quality
        // The source's own comments were registered for the resolved address; the relay address the copy
        // plays from needs them too, or the next episode falls back to auto-matching and loses them (#9650).
        DanmakuSource.reregister(from: resolved.url, to: local)
        Diagnostics.shared.record(.info, "catalog", "next episode starts from its precached prefix")
        return started
    }

    /// The queued episode started playing by itself: it becomes the one playing, as if it had been chosen.
    func advance(to next: Channel, from channel: Channel) {
        if CloudFiles.isFile(next.url) || next.url.scheme == DownloadLibrary.scheme, playing == channel { playing = next; return }
        guard playing == channel, let catalog = catalog(for: channel) else { return }
        cancelEpisodeSelection()
        remember(catalog.video, client: catalog.client, for: next)
        playing = next
    }

    /// The queue moved a video floating in Picture in Picture on to its next episode: the episode list follows, so the
    /// one after can be queued too, and nothing opens over the app (#1719).
    func followFloating(to next: Channel, from channel: Channel) {
        guard let catalog = catalog(for: channel) else { return }
        remember(catalog.video, client: catalog.client, for: next)
    }

    func catalog(for channel: Channel) -> PlaybackCatalog? {
        guard let catalog = playbackCatalog, catalog.scope == channel.historyContext?.id else { return nil }
        return catalog
    }

    func nextEpisode(after channel: Channel) -> Episode? {
        guard let context = channel.historyContext else { return nil }
        return catalog(for: channel)?.playlist.next(after: context)
    }

    func previousEpisode(before channel: Channel) -> Episode? {
        guard let context = channel.historyContext else { return nil }
        return catalog(for: channel)?.playlist.previous(before: context)
    }

    /// A season that is a title of its own on the source (#11888): its last episode ended and Auto-play Next
    /// is on, so the next season is found the way Other Seasons finds it (`SeasonTitles.discover`) and its
    /// first episode plays, on the first line that can play, as that season's own page would open. False
    /// when there is no next season on this source, it has no episodes yet, or the search fails: the caller
    /// then ends as it did before. A video whose lines are its seasons never reaches here, as its playlist
    /// already crosses (`EpisodePlaylist.next`).
    func playNextSeason(after channel: Channel) async -> Bool {
        guard playing == channel, autoPlayNext, let catalog = catalog(for: channel),
              nextEpisode(after: channel) == nil,
              SeasonsButton.offered(for: catalog.video, episodes: catalog.video.episodes.count, site: catalog.client.site)
        else { return false }
        let own = SeasonTitles.parse(catalog.video.name).season ?? 1
        let client = catalog.client, ended = catalog.video
        do {
            // A source that doesn't answer must not hold the ended episode on screen.
            let seasons = try await AgentToolKit.withTimeout(10, "The search for the next season") {
                try await SeasonTitles.discover(for: ended) { query in
                    try await client.list(category: nil, query: query, page: 1).videos
                }
            }
            guard playing == channel, let found = seasons.first(where: { $0.season == own + 1 }) else { return false }
            let detail = try await client.detail(found.video.id)
            guard playing == channel, !detail.episodes.isEmpty else { return false }
            // The details may answer under another id than the season was found by; history keeps the found
            // one, as a season's own page keeps the id it was opened with.
            let video = detail.opened(as: found.video.id)
            let flags = EpisodePlaylist(video.episodes).flags
            let flag = CloudDrive.preferredFlag(flags) ?? flags.first ?? ""
            guard let first = video.episodes.first(where: { $0.flag == flag }) else { return false }
            Diagnostics.shared.record(.info, "catalog", "season \(own) ended; playing season \(own + 1) first episode")
            selectEpisode(first, from: channel, season: video)
            return true
        } catch {
            if !(error is CancellationError) {
                Diagnostics.shared.record(.warning, "catalog", "next season not found \(Diagnostics.describe(error))")
            }
            return false
        }
    }

    /// The same episode on a transcoded line (FTY's 智 lines are the drive's own HLS) when the
    /// playing original can't play here. The same drive's line comes first: 夸父原1 → 夸父智1.
    func transcodedLine(for channel: Channel) -> Episode? {
        guard let context = channel.historyContext, let catalog = catalog(for: channel) else { return nil }
        let current = context.episodeFlag
        let candidates = catalog.video.episodes.filter {
            $0.name == context.episodeName && $0.flag != current && $0.flag.contains("智")
        }
        let sameDrive = current.replacingOccurrences(of: "原", with: "智").replacingOccurrences(of: "无限", with: "智")
        return candidates.first { $0.flag == sameDrive } ?? candidates.first
    }

    /// The same episode on the video's other lines, for automatic fallback and the failure screen's Switch Line (#2560).
    func alternateLines(for channel: Channel) -> [Episode] {
        guard let context = channel.historyContext, let catalog = catalog(for: channel) else { return [] }
        return catalog.playlist.alternates(for: context)
    }

    /// The next line the viewer can switch to from the failure screen: an untried line first, else the first other line.
    func nextLineChoice(for channel: Channel) -> Episode? {
        guard let context = channel.historyContext else { return nil }
        return lineFallback.nextManual(for: context, candidates: alternateLines(for: channel))
    }

    /// Automatically tries the next safe untried line for the same episode when the current line fails (at most
    /// `PlaybackLineFallback.limit` switches per episode). If resolving that line fails, tries the next safe candidate
    /// within the same budget before reporting the failure back to `session`.
    func switchToFallbackLine(from channel: Channel, session: PlaybackSession) -> String? {
        guard playing == channel, let context = channel.historyContext else { return nil }
        let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        let candidates = alternateLines(for: channel)
        guard let next = lineFallback.nextAutomatic(for: context, candidates: candidates,
                                                    allowed: { CloudDrive.canAutoPlay($0.flag, accounts: accounts) }) else {
            // No safe line of this source is left: another source's copy of the episode (#10757).
            return autoSwitchSourceAfterFailure(from: channel, session: session)
        }
        let label = next.flag.isEmpty ? L10n.text("another line") : next.flag
        selectEpisode(next, from: channel) { [weak self, weak session] message in
            guard let self, let session else { return }
            if let another = self.switchToFallbackLine(from: channel, session: session) {
                session.beginLineSwitch(to: another, failedFlag: next.flag)
            } else {
                session.lineSwitchFailed(message)
            }
        }
        return label
    }

    /// Re-resolves the playing catalog episode from its source when the viewer taps Try Again, so expired links
    /// and dead plugin loopback ports get a fresh address instead of retrying the stale URL (#1642).
    /// Returns false when `channel` isn't a re-resolvable catalog episode, so the caller restarts it directly.
    @discardableResult
    func retryPlayback(for channel: Channel, session: PlaybackSession, fallback: @escaping @MainActor () -> Void) -> Bool {
        lineFallback.reset()
        sourceFallback.reset()
        cancelAutoSourceSwitch()
        guard playing == channel, let context = channel.historyContext, let catalog = catalog(for: channel),
              !LiveCatalog.isRoom(channel.url),
              let episode = catalog.video.episodes.first(where: { $0.id == context.episodeID && $0.flag == context.episodeFlag })
                ?? catalog.video.episodes.first(where: { $0.id == context.episodeID }) else { return false }
        session.saveHistory()
        let resume = session.position > 1 ? session.position
            : (playbackHistory.entries.first(where: { $0.id == context.id })?.resumePosition(for: episode) ?? channel.resumePosition)
        session.beginRetry()
        cancelEpisodeSelection()
        let request = episodeRequest
        resolvingEpisode = episode; episodeError = nil
        episodeTask = Task { [weak self, weak session] in
            guard let self else { return }
            defer { if self.episodeRequest == request { self.resolvingEpisode = nil; self.episodeTask = nil } }
            do {
                let resolved = try await catalog.client.playback(episode)
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                let fresh = self.catalogChannel(resolved, video: catalog.video, episode: episode, client: catalog.client, resumePosition: resume)
                if fresh == channel { fallback() } else { self.playing = fresh }
            } catch {
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                Diagnostics.shared.failure("catalog", "retry episode \(catalog.client.reportContext) flag=\(episode.flag)", error)
                if session != nil { fallback() }
            }
        }
        return true
    }

    /// Plays the episode `channel` plays in another of the qualities its source offers, from where it is now, and keeps
    /// that quality for the source (#2371, #2500, #3072). The source is asked again: the plan's addresses can be
    /// short-lived. When the other quality doesn't play, the player says so, and Try Again resolves the source's
    /// remembered quality again.
    func switchQuality(to name: String, from channel: Channel, session: PlaybackSession) {
        guard playing == channel, name != channel.quality, channel.qualities.contains(name),
              let context = channel.historyContext, let catalog = catalog(for: channel),
              let episode = catalog.video.episodes.first(where: { $0.id == context.episodeID && $0.flag == context.episodeFlag })
                ?? catalog.video.episodes.first(where: { $0.id == context.episodeID }) else { return }
        session.saveHistory()
        let resume = session.position > 1 ? session.position : channel.resumePosition
        cancelEpisodeSelection()
        let request = episodeRequest
        resolvingEpisode = episode; episodeError = nil
        session.beginQualitySwitch(to: name)
        episodeTask = Task { [weak self, weak session] in
            guard let self else { return }
            defer { if self.episodeRequest == request { self.resolvingEpisode = nil; self.episodeTask = nil } }
            do {
                let plan = try await catalog.client.preparePlayback(episode)
                guard let choice = plan.choices.first(where: { $0.name == name }) else {
                    throw TVError.unsupported(L10n.text("The source no longer offers this quality for this episode."))
                }
                let resolved = try await catalog.client.resolvePlayback(plan, choice: choice)
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                // The next episode resolved ahead is in the quality before: it is resolved again, in this one.
                self.nextAheadTask?.task.cancel(); self.nextAheadTask = nil; self.nextAhead = nil
                self.precacheTask?.cancel(); self.precacheTask = nil; self.precacheFor = nil; self.precacheNeedsSignIn = nil; self.precacheProgressOwner = nil
                let fresh = self.catalogChannel(resolved, video: catalog.video, episode: episode, client: catalog.client, resumePosition: resume)
                self.playing = fresh
                // Kept for the source once its picture shows: a source can hand over an address that then doesn't play,
                // and Try Again on that failure should play the quality kept before, not this one again.
                let site = catalog.client.site.key
                Task { [weak self, weak session] in
                    for _ in 0..<240 {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard let self, self.playing == fresh else { return }
                        if session?.showsPicture == true { return RememberedQuality.remember(choice.name, for: site) }
                    }
                }
            } catch {
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                Diagnostics.shared.failure("catalog", "quality \(catalog.client.reportContext) flag=\(episode.flag)", error)
                let reason = ErrorPresentation.reason(for: error)
                self.episodeError = reason
                session?.lineSwitchFailed(reason)
            }
        }
    }

    /// A season picked in Other Seasons has its own history and episode list, even when episode IDs repeat.
    func selectEpisode(_ episode: Episode, from channel: Channel, season: Video? = nil, failed: ((String) -> Void)? = nil) {
        guard playing == channel, let catalog = catalog(for: channel) else { return }
        let video = season ?? catalog.video
        guard video.episodes.contains(episode) else { return }
        let sameTitle = video.id == catalog.video.id
        let client = sameTitle || LentSubscriptions.shared.contains(catalog.client.origin) ? catalog.client : subscription.map { catalog.client.applying($0) } ?? catalog.client
        cancelEpisodeSelection()
        let request = episodeRequest
        resolvingEpisode = episode; episodeError = nil
        // The episode playing, on another line (one too slow to watch, say): it goes on from here, not from the start (#1300).
        PlaybackSession.current?.saveHistory()
        let resume = !sameTitle ? nil : channel.historyContext.flatMap { context in
            PlaybackHistoryEntry.resumePosition(for: episode, among: video.episodes, after: context, startedAt: channel.resumePosition,
                                                saved: playbackHistory.entries.first { $0.id == context.id })
        }
        episodeTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.episodeRequest == request { self.resolvingEpisode = nil; self.episodeTask = nil } }
            do {
                // Resolved ahead while a short episode played, Next starts it at once.
                let resolved: Channel
                if sameTitle, let ahead = await self.nextAhead(for: episode) {
                    resolved = ahead
                } else {
                    resolved = await self.precached(try await client.playback(episode))
                }
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                let next = self.catalogChannel(resolved, video: video, episode: episode, client: client, resumePosition: resume)
                if !sameTitle, let scope = channel.historyContext?.id { self.keepInWatchPage(next, of: scope) }
                self.playing = next
            } catch {
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                Diagnostics.shared.failure("catalog", "episode \(client.reportContext) flag=\(episode.flag)", error)
                // The plugin's line data for this title expired while the device slept (#4131, #4081), so every
                // line of it failed and Next/Previous dead-ended, though Continue Watching played: resume asks for
                // the details again. Do the same here, then try the episode's other lines, and only surface the
                // first error when none of them plays (#3513).
                let firstError = error
                let context = PlaybackHistoryContext(origin: client.origin, site: client.site, video: video, episode: episode)
                // Next, Previous or another episode of the same line may go on to another line as automatic line
                // fallback does: never to a drive line that would ask to sign in. A line the viewer (or that fallback)
                // chose is only asked for again.
                let sameLine = episode.flag == channel.historyContext?.episodeFlag
                let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
                let recovered = try? await EpisodeRecovery.recover(context, in: video,
                                                                   otherLine: { sameLine && CloudDrive.canAutoPlay($0.flag, accounts: accounts) },
                                                                   details: { try await client.detail(video.id) },
                                                                   play: { await self.precached(try await client.playback($0)) })
                guard !Task.isCancelled, self.episodeRequest == request, self.playing == channel else { return }
                guard let recovered else {
                    let reason = ErrorPresentation.reason(for: firstError)
                    self.episodeError = reason
                    failed?(reason)
                    return
                }
                Diagnostics.shared.record(.info, "catalog", "episode \(client.reportContext) recovered"
                                          + (recovered.episode.flag == episode.flag ? " on its line" : " on another line"))
                // The fresh details go on to the player, so its later Next/Previous use the new list.
                let next = self.catalogChannel(recovered.played, video: recovered.video, episode: recovered.episode,
                                               client: client, resumePosition: resume)
                if !sameTitle, let scope = channel.historyContext?.id { self.keepInWatchPage(next, of: scope) }
                self.playing = next
            }
        }
    }

    /// The other source being switched to from the player (`SourceTitleMatch.Candidate.id`), and why the last one didn't play.
    private(set) var switchingSource: String?
    var sourceSwitchError: String?
    @ObservationIgnored private var sourceSwitchTask: Task<Void, Never>?
    /// A title switched to another source or season from an iPhone watch page: its scope (`historyContext.id`) → the page's, so the
    /// page's own player goes on showing it rather than the full-screen one (#3981).
    @ObservationIgnored private(set) var switchedSourceScopes: [String: String] = [:]

    /// Change Source in the player (#3981): the episode playing, from `candidate`'s copy of the title, in the same player,
    /// from `position`. Going back to the search results to pick another source was the only way before.
    func switchSource(to candidate: SourceTitleMatch.Candidate, from channel: Channel, position: Double?) {
        // Whether the copy playing failed: only then does a favorite move to the new one. A viewer comparing sources keeps it.
        let wasDead = PlaybackSession.current?.error != nil || position == nil
        cancelAutoSourceSwitch()
        sourceSwitchTask?.cancel()
        sourceSwitchTask = Task { [weak self] in
            await self?.attemptSourceSwitch(to: candidate, from: channel, position: position, wasDead: wasDead)
        }
    }

    /// One source switch, the viewer's or the automatic fallback's (#10757): resolves `candidate`'s copy of the
    /// episode playing and plays it in the same player. False when it could not be resolved, with the reason in
    /// `sourceSwitchError`; a cancelled or superseded switch is false too and says nothing.
    @discardableResult
    private func attemptSourceSwitch(to candidate: SourceTitleMatch.Candidate, from channel: Channel,
                                     position: Double?, wasDead: Bool, automatic: Bool = false) async -> Bool {
        guard playing == channel, let config = subscription, let context = channel.historyContext,
              let catalog = catalog(for: channel) else { return false }
        switchingSource = candidate.id; sourceSwitchError = nil
        defer { if switchingSource == candidate.id { switchingSource = nil } }
        let client = CatalogClient(site: candidate.site, origin: config.origin, jarURL: config.spiderURL).applying(config)
        let current = context.episode(in: catalog.video.episodes), playingEpisodes = catalog.video.episodes
        do {
            // A source that never answers left the sheet spinning with every row disabled and
            // no way out but killing the app (#9030, #8987). Each call is given 30 seconds —
            // resolving can take twenty — and `withTimeout` returns even when a plugin call
            // ignores cancellation, so the switch always ends one way or the other.
            let video = try await AgentToolKit.withTimeout(30, "Changing source") { try await client.detail(candidate.video.id) }
            guard let episode = SourceSwitch.episode(for: current, among: playingEpisodes, in: video.episodes) else {
                throw TVError.unsupported(L10n.text("This source doesn't have this episode yet."))
            }
            if automatic, !CloudDrive.canAutoPlay(episode.flag) { throw TVError.unsupported(L10n.text("No other source could play this episode.")) }
            let resolved = try await AgentToolKit.withTimeout(30, "Changing source") { try await client.playback(episode) }
            guard !Task.isCancelled, playing == channel else { return false }
            // Where it is now, not where it was when the source was tapped: resolving the other
            // source can take twenty seconds, and the video played on meanwhile — resuming at the
            // tapped position replayed those seconds. The tapped position is only a fallback.
            let fresh = PlaybackSession.current?.currentSeconds
            // A copy that failed says zero.
            let resumeAt = fresh.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? position
            // Where it was: the same episode goes on from there; a film or episode that only matched by its place starts over.
            let sameNumber = current.flatMap { TMDBMatch.episodeNumber($0.name) } != nil || playingEpisodes.count <= 1
            PlaybackSession.current?.saveHistory()
            let next = catalogChannel(resolved, video: video, episode: episode, client: client,
                                      resumePosition: sameNumber ? resumeAt : nil)
            keepInWatchPage(next, of: context.id)
            Diagnostics.shared.record(.info, "catalog", "switched source \(catalog.client.reportContext) -> \(client.reportContext)")
            playing = next
            // The new source plays: a favorite of the old copy now points at this one, in its
            // place in the list (#4775), instead of staying on the source that failed.
            if wasDead, let moved = next.historyContext?.favoriteItem() {
                favorites.replace(context.favoriteItem(), with: moved)
            }
            return true
        } catch {
            guard !Task.isCancelled, playing == channel else { return false }
            Diagnostics.shared.failure("catalog", "switch source \(client.reportContext)", error)
            sourceSwitchError = error is AgentToolError
                ? L10n.text("That source didn't answer in time. Try another one.")
                : ErrorPresentation.reason(for: error)
            return false
        }
    }

    @ObservationIgnored private var autoSourceTask: Task<Void, Never>?
    @ObservationIgnored private var autoSourceSearch: PlayerSources?

    /// Every safe line of the source playing has failed: look for the same episode on the other sources and
    /// play it from the first that answers (#10757), at most `PlaybackSourceFallback.limit` of them. Returns
    /// what the waiting screen names, or nil when automatic switching is off, spent, or not for this channel —
    /// the failure screen then shows as before. Apple TV has no Change Source sheet, but the search behind
    /// it (`PlayerSources`) runs there too, so this does as well (#6967).
    private func autoSwitchSourceAfterFailure(from channel: Channel, session: PlaybackSession) -> String? {
        guard autoSwitchSource, autoSourceTask == nil, playing == channel, subscription != nil,
              catalog(for: channel) != nil, let context = channel.historyContext,
              !context.videoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let scope = PlaybackSourceFallback.scope(for: context)
        guard sourceFallback.canTry(scope: scope) else { return nil }
        sourceFallback.markSiteTried(scope: scope, site: context.sourceKey)
        // The engine-aware position, as Change Source reads it: an mpv/AetherEngine file's AVPlayer stays empty at zero.
        let seconds = session.currentSeconds
        let position = seconds.isFinite && seconds > 0 ? seconds : channel.resumePosition
        autoSourceTask = Task { [weak self, weak session] in
            await self?.runAutoSourceSwitch(from: channel, scope: scope, position: position, session: session)
        }
        return L10n.text("another source")
    }

    /// Searches the other sources for the title, as Change Source's sheet does, and tries their copies best
    /// first. A copy that resolves but then won't play fails in the player again, which comes back here for
    /// the next source within the same budget; a copy that won't even resolve is passed over at once.
    private func runAutoSourceSwitch(from channel: Channel, scope: String, position: Double?,
                                     session: PlaybackSession?) async {
        // A cancelled one was let go of already; the reference may be the next one's.
        defer { if !Task.isCancelled { autoSourceTask = nil } }
        guard let context = channel.historyContext else { return }
        let sources = PlayerSources()
        autoSourceSearch = sources
        defer {
            sources.stop()
            if autoSourceSearch === sources { autoSourceSearch = nil }
        }
        sources.start(self, name: context.videoName, year: context.year, playing: context.sourceKey)
        // A search of many sources can run for minutes; the viewer is waiting on a failure screen, so a
        // decisive copy is tried as soon as it answers, any copy after a short grace, and the whole
        // attempt is given a minute before the failure screen takes over.
        let grace = Date().addingTimeInterval(10), deadline = Date().addingTimeInterval(60)
        while !Task.isCancelled, playing == channel, Date() < deadline {
            // Only the work itself: a later season, another kind, or another year is not switched to unseen.
            let eligible = sources.matches.filter { $0.laterSeason == nil && $0.kind != .other && $0.year != .other }
            if let first = eligible.first, sources.finished || first.decisive || Date() >= grace {
                // A switch the viewer started meanwhile takes over; this one stands down.
                guard switchingSource == nil else { return }
                guard let id = sourceFallback.next(scope: scope,
                                                   candidates: eligible.map { (id: $0.id, site: $0.site.key) }),
                      let candidate = eligible.first(where: { $0.id == id }) else { break }
                session?.beginLineSwitch(to: candidate.site.name)
                // The favorite stays where it is: nobody has seen this copy play yet.
                if await attemptSourceSwitch(to: candidate, from: channel, position: position, wasDead: false, automatic: true) {
                    return
                }
                continue
            }
            if sources.finished { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard !Task.isCancelled, playing == channel else { return }
        Diagnostics.shared.record(.warning, "catalog", "no other source could play the episode")
        session?.lineSwitchFailed(sourceSwitchError ?? L10n.text("No other source could play this episode."))
    }

    private func cancelAutoSourceSwitch() {
        autoSourceTask?.cancel(); autoSourceTask = nil
        autoSourceSearch?.stop(); autoSourceSearch = nil
    }

    /// `next`, another source's copy or another season of the title playing as `scope`, goes on in that title's iPhone
    /// watch page. Without this the page let go of its player in Full Screen while the player's own sheet still held the
    /// screen sideways: the sound played on without its picture, and the app stayed in landscape (#8724).
    func keepInWatchPage(_ next: Channel, of scope: String) {
        guard let nextScope = next.historyContext?.id else { return }
        let page = switchedSourceScopes[scope] ?? scope
        guard watchPageScopes.contains(page) || watchPageScopes.contains(scope) else { return }
        switchedSourceScopes[nextScope] = page
        watchPageScopes.insert(nextScope)
    }

    func cancelSourceSwitch() {
        sourceSwitchTask?.cancel(); sourceSwitchTask = nil; switchingSource = nil
        cancelAutoSourceSwitch()
    }


    func cancelEpisodeSelection() {
        episodeRequest = UUID()
        episodeTask?.cancel(); episodeTask = nil; resolvingEpisode = nil
    }

    /// Resumes a watched title. Choosing another title while one is still being prepared switches
    /// to it: the earlier request is cancelled, which also stops its plugin call.
    func resume(_ entry: PlaybackHistoryEntry) {
        guard resumingHistoryID != entry.id else { return }
        resumeTask?.cancel()
        resumingHistoryID = entry.id
        resumeTask = Task { await resumeHistory(entry) }
    }

    /// Switches a Continue Watching or History entry directly to another source, matching its saved episode and position (#11428).
    func switchHistorySource(_ entry: PlaybackHistoryEntry, to candidate: SourceTitleMatch.Candidate) {
        resumeTask?.cancel()
        resumingHistoryID = entry.id
        resumeTask = Task { await runHistorySourceSwitch(entry, to: candidate) }
    }

    private func runHistorySourceSwitch(_ entry: PlaybackHistoryEntry, to candidate: SourceTitleMatch.Candidate) async {
        resumingHistoryID = entry.id
        defer { if resumingHistoryID == entry.id, !Task.isCancelled { resumingHistoryID = nil } }
        guard let config = subscription else { return }
        let client = CatalogClient(site: candidate.site, origin: config.origin, jarURL: config.spiderURL).applying(config)
        do {
            let video = try await AgentToolKit.withTimeout(30, "Changing source") { try await client.detail(candidate.video.id) }
            guard let episode = SourceSwitch.episode(named: entry.context.episodeName, in: video.episodes) else {
                throw TVError.unsupported(L10n.text("This source doesn't have this episode yet."))
            }
            let resolved = try await AgentToolKit.withTimeout(30, "Changing source") { try await client.playback(episode) }
            guard !Task.isCancelled else { return }
            let sameEpisode = TMDBMatch.episodeNumber(entry.context.episodeName) != nil || video.episodes.count <= 1
            let resumeAt = (!entry.completed && entry.position > 0 && sameEpisode) ? entry.position : nil
            Diagnostics.shared.record(.info, "catalog", "switched history source \(entry.context.sourceKey) -> \(client.reportContext)")
            playing = catalogChannel(resolved, video: video, episode: episode, client: client, resumePosition: resumeAt)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "switch history source \(client.reportContext)", error)
            self.error = error is AgentToolError
                ? L10n.text("That source didn't answer in time. Try another one.")
                : ErrorPresentation.reason(for: error)
        }
    }

    func cancelResume() {
        resumeTask?.cancel(); resumeTask = nil
        resumingHistoryID = nil
    }

    /// The source a watched title came from. Any enabled subscription can hold it: it is found by its own origin
    /// and original key, or by that key and its name when this device reaches the subscription at another address
    /// (#2064, #9821). Nil for Cloud Files, and once the source is gone.
    func historyClient(_ entry: PlaybackHistoryEntry) -> CatalogClient? {
        guard entry.context.sourceKey != CloudFiles.sourceKey else { return nil }
        if let config = subscription, let site = config.site(forHistory: entry.context) {
            return CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(pageRules(config))
        }
        // A title of a drive that isn't among the subscription's sources: a WebDAV share's, opened from Cloud Files' posters.
        return CloudFilesSource.drive(sourceKey: entry.context.sourceKey).map { CloudFilesSource.client($0, origin: entry.context.origin) }
    }

    /// `config`'s page rules, kept until the subscription changes.
    private func pageRules(_ config: Subscription) -> CatalogClient.PageRules {
        if let kept = keptPageRules, kept.revision == subscriptionRevision { return kept.rules }
        let rules = CatalogClient.PageRules(config)
        keptPageRules = (subscriptionRevision, rules)
        return rules
    }

    /// A watched episode of a listening source (#289) resumes in the music player. On an iPhone its watch page isn't
    /// opened first: the player covered it at once and left it behind, so the page flashed (#3407).
    func resumesInMusicPlayer(_ entry: PlaybackHistoryEntry, client: CatalogClient) -> Bool {
        AudioSources.isCandidate(client.site, origin: client.origin) && !AudioSourceVerdicts(defaults: playbackDefaults).showsVideo(entry.context)
    }

    func resumeHistory(_ entry: PlaybackHistoryEntry) async {
        // #11715: on Apple TV nothing opens until this finishes, so a slow resume looks like no response at all.
        // The stages are timed into the diagnostic log below, so the next report says which one took the seconds:
        // the detail (a cold plugin or the source's server), the playback resolve, or neither (before or after here).
        let began = Date()
        var detailBegan: Date?, playbackBegan: Date?
        var detailSeconds = 0.0, playbackSeconds = 0.0
        resumingHistoryID = entry.id
        defer { if resumingHistoryID == entry.id, !Task.isCancelled { resumingHistoryID = nil } }
        // Played into the credits counts as finished here too (#10620), with this title's marked
        // outro where it has one: Continue goes on to the next episode instead of the credit roll.
        let skip = EpisodeSkipSettings.load(scope: entry.id, defaults: playbackDefaults)
        let finished = entry.finished(outro: skip)
        // A source may have disappeared since this online row was saved; a matching complete download still resumes locally.
        // Not a finished episode: that one goes on to the next episode, which the source has to list.
        if !finished, let saved = DownloadLibrary.shared.completedItem(for: entry.context) {
            playing = savedChannel(saved)
            return
        }
        if entry.context.sourceKey == CloudFiles.sourceKey { return resumeFile(entry) }
        guard let config = subscription, let client = historyClient(entry) else {
            // The source is gone (#3410): instead of dead-ending with an error, search the current
            // sources by the saved title and let the user pick one — the same route Discover's
            // detail pages take. Not auto-playing the first match: it might be the wrong title.
            // The search page itself shows no results when no current source has it, so the old
            // error is only kept when there is nothing to search for at all.
            if subscription != nil, !entry.context.videoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchVideos(entry.context.videoName)
            } else {
                error = L10n.text("This history source is no longer in the current subscription. Restore that subscription to continue.")
            }
            return
        }
        let site = client.site
        // An episode saved on this device plays from it, where it stopped, with no request to the source (#960).
        let savedEpisode = Episode(id: entry.context.episodeID, name: entry.context.episodeName, address: "", flag: entry.context.episodeFlag)
        if !finished, let saved = DownloadLibrary.shared.item(for: DownloadSource(site: site, videoID: entry.context.videoID, episode: savedEpisode)),
           saved.status == .completed {
            playing = savedChannel(saved)
            return
        }
        let previousPlayback = playing
        // What the source's episodes lacked when the saved one wasn't among them, for the failure report.
        var missing: String?
        do {
            detailBegan = Date()
            // Plugin/API sources resolve an episode again. Direct-file APIs must refresh
            // their detail first so an expiring media address never becomes a resume shortcut.
            let useCache = site.type == 3 || site.type == 4
            var video = try await client.detail(entry.context.videoID, cached: useCache)
            let cached = useCache ? entry.context.episode(in: video.episodes) : nil
            if useCache, cached == nil {
                // A six-hour detail snapshot can hold an episode list the source has since changed.
                // A fresh search finds it, so ask the source again before giving up.
                try Task.checkCancellation()
                video = try await client.detail(entry.context.videoID)
            }
            // A finished episode goes on to the next one on its line; the line's last, or one the
            // details no longer list, falls back to the saved episode from its start, as before.
            let next = finished ? entry.continuation(in: video.episodes, outro: skip) : nil
            guard var episode = next ?? cached ?? entry.context.resumeEpisode(inFreshDetail: video.episodes) else {
                missing = entry.context.missingEpisodeReason(in: video.episodes)
                // Which episode it was and how far in: the record is dropped here, so the message is all that is left
                // of it, and "an episode" alone left the viewer guessing which one to look for (#5464).
                throw TVError.unsupported(entry.context.episodeUnavailableMessage(stoppedAt: entry.position))
            }
            detailSeconds = detailBegan.map { Date().timeIntervalSince($0) } ?? 0
            playbackBegan = Date()
            var channel: Channel
            do { channel = try await client.playback(episode) }
            catch {
                try Task.checkCancellation()
                video = try await client.detail(entry.context.videoID)
                guard let refreshed = entry.context.resumeEpisode(inFreshDetail: video.episodes) else { throw error }
                episode = refreshed
                let firstError = error
                do {
                    channel = try await client.playback(refreshed)
                } catch {
                    // The saved line's plugin failed (a drive's quota, a dead share) while another line of
                    // the same episode may play (#3513): try each other line in turn, and only surface the
                    // saved line's error when none of them plays.
                    let context = PlaybackHistoryContext(origin: client.origin, site: client.site, video: video, episode: episode)
                    var resolved: Channel?
                    for alternate in EpisodePlaylist(video.episodes).alternates(for: context) {
                        try Task.checkCancellation()
                        if let next = try? await client.playback(alternate) { resolved = next; episode = alternate; break }
                    }
                    guard let resolved else { throw firstError }
                    channel = resolved
                }
            }
            // A plugin's episode ids can carry the address of its own local server (127.0.0.1:<port>). The six-hour
            // snapshot names the port the plugin had when it was saved; started again (a relaunch), it listens on
            // another, and every line of the title refused until the cache was cleared (#5856, #5894). Read afresh,
            // the details name the port it has now.
            if useCache, await PlaybackFailure.loopbackPortRefuses(channel.url) {
                try Task.checkCancellation()
                if let fresh = try? await client.detail(entry.context.videoID), let refreshed = entry.context.resumeEpisode(inFreshDetail: fresh.episodes),
                   let renewed = try? await client.playback(refreshed) {
                    Diagnostics.shared.record(.info, "catalog", "resume source=\(entry.context.sourceKey) saved details named a dead loopback port; read again")
                    video = fresh; episode = refreshed; channel = renewed
                }
            }
            playbackSeconds = playbackBegan.map { Date().timeIntervalSince($0) } ?? 0
            guard !Task.isCancelled, playing == previousPlayback, subscription?.origin == config.origin else { return }
            Diagnostics.shared.record(.info, "catalog", String(format: "resume source=%@ type=%d detail=%.2fs playback=%.2fs total=%.2fs",
                                                               entry.context.sourceKey, site.type, detailSeconds, playbackSeconds,
                                                               Date().timeIntervalSince(began)))
            // A source whose details carry no poster keeps the one saved with the entry.
            playing = catalogChannel(channel, video: video.keepingPoster(entry.context.poster, headers: entry.context.posterHeaders),
                                     episode: episode, client: client, resumePosition: finished ? 0 : entry.resumePosition)
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            // A source whose titles last only as long as its plugin runs (#3938) answers nothing for the saved one after
            // a restart: found again by its own search, the saved episode plays from there.
            if missing == nil, site.type == 3, let found = try? await client.refind(entry.context) {
                guard !Task.isCancelled, playing == previousPlayback, subscription?.origin == config.origin else { return }
                Diagnostics.shared.record(.info, "catalog", "resume source=\(entry.context.sourceKey) found again by search")
                playing = catalogChannel(found.channel, video: found.video.keepingPoster(entry.context.poster, headers: entry.context.posterHeaders),
                                         episode: found.episode, client: client, resumePosition: finished ? 0 : entry.resumePosition)
                return
            }
            guard !Task.isCancelled else { return }
            // Something else plays by now: this failure is no news, and its alert closed that player (#11674).
            guard playing == previousPlayback else {
                Diagnostics.shared.record(.info, "catalog", "resume source=\(entry.context.sourceKey) failed after something else started")
                return
            }
            if detailSeconds == 0, let detailBegan { detailSeconds = Date().timeIntervalSince(detailBegan) }
            if playbackSeconds == 0, let playbackBegan { playbackSeconds = Date().timeIntervalSince(playbackBegan) }
            Diagnostics.shared.record(.info, "catalog", String(format: "resume source=%@ type=%d detail=%.2fs playback=%.2fs total=%.2fs failed",
                                                               entry.context.sourceKey, site.type, detailSeconds, playbackSeconds,
                                                               Date().timeIntervalSince(began)))
            Diagnostics.shared.failure("catalog", "resume source=\(entry.context.sourceKey)" + (missing.map { " missing=\($0)" } ?? ""), error)
            self.error = L10n.text("Unable to resume playback: %@", error.localizedDescription)
        }
    }
}

#if os(macOS)
extension Store {
    /// The Developer ID app uses `com.jo32.yingxia.macos`. Adopt settings from the previous Mac
    /// domains once, newest first, keeping any values already set in this domain. The app isn't
    /// sandboxed, so it can read the old domains. Application Support and Caches keep their
    /// `com.tvbox.yingxia` folder and need nothing.
    static func adoptPreviousBundleDefaults(_ defaults: UserDefaults) {
        for previous in ["com.jo32.yingxia.mac", "com.tvbox.yingxia.mac"] {
            let done = "adoptedDefaults." + previous
            guard Bundle.main.bundleIdentifier != previous, !defaults.bool(forKey: done) else { continue }
            for (key, value) in defaults.persistentDomain(forName: previous) ?? [:] where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            defaults.set(true, forKey: done)
        }
    }
}
#endif

/// How this build reaches people. App Store and TestFlight builds are archived with
/// `SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) APPSTORE'`; direct downloads and sideloaded
/// builds leave it out. `-qaAppStore 1` makes a debug build act as one.
enum Distribution {
    static var isAppStore: Bool {
        #if APPSTORE
        return true
        #elseif DEBUG
        return UserDefaults.standard.bool(forKey: "qaAppStore")
        #else
        return false
        #endif
    }

    /// An App Store build installed from TestFlight, which leaves a sandbox receipt. A build promoted to the
    /// App Store gets a production receipt, so it stops sending people to TestFlight. `-qaTestFlight 1` in debug builds.
    static let isTestFlight: Bool = {
        #if APPSTORE
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #elseif DEBUG
        return UserDefaults.standard.bool(forKey: "qaTestFlight")
        #else
        return false
        #endif
    }()
}

// MARK: Cloud Files

/// A Cloud Files folder being played through: its files of the kind chosen, in order.
struct CloudFilesFolder {
    let drive: CloudFilesDrive
    let id: String
    let name: String
    let files: [CloudFile]
    /// The folder's subtitle files and archives (#576), offered beside each of its videos.
    var subtitles: [ExternalSubtitle] = []
}

extension Store {
    /// Plays a file from Cloud Files, where it was left if it was being watched; the folder's other
    /// files follow it.
    func playFile(_ file: CloudFile, in folder: CloudFilesFolder) {
        // An audio file plays in the music player, with the folder's other audio files as its queue (#7896).
        if MusicCloudFiles.isSong(file, in: folder.drive) { playSongs(from: file, in: folder); return }
        let channel = CloudFiles.channel(file, in: folder.drive, folder: folder.id, folderName: folder.name, subtitles: folder.subtitles)
        let saved = playbackHistory.entries.first { $0.id == channel.historyContext?.id && $0.context.episodeID == file.id && !$0.completed }
        filesFolder = folder
        playing = saved.map { CloudFiles.channel(file, in: folder.drive, folder: folder.id, folderName: folder.name, resumePosition: $0.resumePosition,
                                                 subtitles: folder.subtitles) } ?? channel
    }

    /// A Cloud Files folder's audio files in the music player, from `file` (#7896): each streams from the drive when its
    /// turn comes. Opened as a listening source's chapter opens it on iPhone and iPad, where the page has no music strip.
    func playSongs(from file: CloudFile, in folder: CloudFilesFolder) {
        var files = folder.files.filter { MusicCloudFiles.isSong($0, in: folder.drive) }
        if !files.contains(where: { $0.id == file.id }) { files = [file] }
        let start = files.firstIndex { $0.id == file.id } ?? 0
        Diagnostics.shared.record(.info, "music", "cloud files queue=\(files.count) drive=\(folder.drive.isAList ? "alist" : folder.drive.key)")
        music.play(MusicQueue(tracks: MusicCloudFiles.tracks(files, in: folder.drive), start: start, source: folder.name))
        #if os(iOS)
        music.presentsPlayer = true
        #endif
    }

    #if !os(tvOS)
    /// Plays a video or song opened with the app from Files, the share sheet or Finder, or picked with Play a File…
    /// (#2755). It is kept as a local file, so it plays and resumes as a Cloud Files folder's file does.
    func playLocalFile(_ url: URL) {
        let name = url.lastPathComponent
        let file = CloudFile(id: "/" + name, name: name, isFolder: false)
        do {
            let drive = CloudFilesDrive.local(try LocalFolders.opened(url))
            guard drive.plays(file) else { throw CloudFilesError.unsupportedFormat(url.pathExtension) }
            playFile(file, in: CloudFilesFolder(drive: drive, id: "/", name: (name as NSString).deletingPathExtension, files: [file]))
        } catch {
            Diagnostics.shared.failure("files", "open local file ext=\(url.pathExtension)", error)
            self.error = error.localizedDescription
        }
    }

    /// Whether a file opened with the app is one to play rather than a subscription file.
    static func playsOpenedFile(_ url: URL) -> Bool {
        url.isFileURL && CloudFile(id: url.path, name: url.lastPathComponent, isFolder: false).isPlayable
            && url.pathExtension.lowercased() != "m3u8"
    }
    #endif

    /// Use an exact episode match, including its source and line. Another episode's newer history belongs to that episode.
    func cachedProgress(_ item: DownloadItem) -> DownloadWatchProgress? {
        let local = item.watchProgress?[profile.id]
        guard let context = item.historyContext(in: subscription),
              let entry = playbackHistory.entries.first(where: { $0.id == context.id }),
              entry.context.episodeID == item.source.episodeID, entry.context.episodeFlag == item.source.flag,
              local.map({ $0.updatedAt < entry.updatedAt }) ?? true else { return local }
        return DownloadWatchProgress(position: entry.position, duration: entry.duration, updatedAt: entry.updatedAt)
    }

    func recordCachedPlayback(_ channel: Channel, position: Double, duration: Double) {
        let library = DownloadLibrary.shared
        guard !library.items.isEmpty else { return }
        let id: String?
        if channel.url.scheme == DownloadLibrary.scheme {
            id = channel.url.host()
        } else if let context = channel.historyContext, let config = subscription,
                  let site = config.sites.first(where: { $0.sourceKey == context.sourceKey && $0.origin(or: config.origin) == context.origin }) {
            let episode = Episode(id: context.episodeID, name: context.episodeName, address: "", flag: context.episodeFlag)
            id = library.item(for: DownloadSource(site: site, videoID: context.videoID, episode: episode))?.id
        } else { return }
        guard let id else { return }
        library.recordPlayback(id: id, profile: profile.id, position: position, duration: duration)
        if let item = library.item(id: id), item.status == .completed { cacheNext(after: item, position: position, duration: duration) }
    }

    /// Cache the Next Episode Automatically (#2492): half way through a cached episode, the one after it on the same line
    /// joins Offline Cache, under its rules (Wi-Fi only, how many at a time). Once an episode; a source that didn't
    /// answer, as on a plane, is asked again five minutes later.
    private func cacheNext(after item: DownloadItem, position: Double, duration: Double) {
        guard UserDefaults.standard.bool(forKey: DownloadLibrary.cachesNextKey), DownloadLibrary.nextIsDue(position: position, duration: duration),
              Date() >= nextCacheAttempts[item.id] ?? .distantPast, let context = item.historyContext(in: subscription) else { return }
        nextCacheAttempts[item.id] = .distantFuture
        Task { [weak self] in
            do {
                guard let self else { return }
                let client = try self.downloadClient(for: item)
                let video = try await client.detail(item.source.videoID)
                guard let next = EpisodePlaylist(video.episodes).next(after: context) else { return }
                let source = DownloadSource(site: client.site, videoID: video.id, episode: next)
                // Already there, even paused by hand: left as it is.
                guard DownloadLibrary.shared.item(for: source) == nil else { return }
                DownloadLibrary.shared.download(source, title: video.name, poster: video.poster, posterHeaders: video.posterHeaders)
                Diagnostics.shared.record(.info, "downloads", "next episode added name=\(next.name)")
            } catch {
                self?.nextCacheAttempts[item.id] = Date().addingTimeInterval(300)
                Diagnostics.shared.failure("downloads", "next episode", error)
            }
        }
    }

    func savedChannel(_ item: DownloadItem) -> Channel {
        let resume = cachedProgress(item)?.resumePosition
        guard var context = item.historyContext(in: subscription) else { return DownloadLibrary.shared.channel(for: item, resumePosition: resume) }
        // A source that left the subscription plays under an offline identity, so its online history
        // entry is found by the episode it names, not by id: the year (and official page) it carries
        // are what danmaku's saved match and the subtitle search are keyed by (#10484, #5663).
        let entry = playbackHistory.entries.first { $0.id == context.id }
            ?? playbackHistory.entries.first { item.matchesHistory($0.context) }
        if context.year == nil { context.year = entry?.context.year }
        if context.officialPage == nil { context.officialPage = entry?.context.officialPage }
        return DownloadLibrary.shared.channel(for: item, context: context, resumePosition: resume)
    }

    func nextFile(after channel: Channel) -> Channel? { file(1, from: channel) }
    func previousFile(before channel: Channel) -> Channel? { file(-1, from: channel) }

    /// The Cloud Files folder `channel` is playing through, when it is one of its files: Previous and Next step
    /// through it, and the player's 选集 lists it (#6320), as a saved show's episodes are listed.
    func folder(for channel: Channel) -> CloudFilesFolder? {
        guard let context = channel.historyContext, context.sourceKey == CloudFiles.sourceKey, let folder = filesFolder,
              folder.drive.key == context.episodeFlag, folder.id == context.videoID,
              folder.files.contains(where: { $0.id == context.episodeID }) else { return nil }
        return folder
    }

    /// The file `offset` places from the playing one in its folder, for the player's Previous and Next. A saved
    /// episode steps through the others saved from its show (#835, #820).
    private func file(_ offset: Int, from channel: Channel) -> Channel? {
        if channel.url.scheme == DownloadLibrary.scheme {
            return DownloadLibrary.shared.neighbor(of: channel.url, offset: offset).map(savedChannel)
        }
        guard let context = channel.historyContext, let folder = folder(for: channel),
              let index = folder.files.firstIndex(where: { $0.id == context.episodeID }),
              folder.files.indices.contains(index + offset) else { return nil }
        return CloudFiles.channel(folder.files[index + offset], in: folder.drive, folder: folder.id, folderName: folder.name, subtitles: folder.subtitles)
    }

    /// Continue Watching on a Cloud Files folder: the file plays at once, and the folder is listed
    /// again meanwhile so the files after it still follow.
    fileprivate func resumeFile(_ entry: PlaybackHistoryEntry) {
        let context = entry.context
        guard let drive = CloudFiles.drive(key: context.episodeFlag) else {
            error = L10n.text("This file's drive is no longer in Cloud Files.")
            return
        }
        filesFolder = nil
        let channel = CloudFiles.channel(context, resumePosition: entry.resumePosition)
        playing = channel
        Task { [weak self] in
            guard let files = try? await CloudFiles.list(drive, folder: context.videoID), let self, self.playing == channel else { return }
            if CloudFiles.isGone(context.episodeID, from: files) {
                return self.cloudFileGone(channel, name: context.episodeName, stoppedAt: entry.position)
            }
            let kind = CloudFile.kind(of: context.episodeName), named = CloudFiles.renamed(files, like: context.episodeName)
            self.filesFolder = CloudFilesFolder(drive: drive, id: context.videoID, name: context.videoName,
                                                files: named.filter { $0.kind == kind && drive.plays($0) },
                                                subtitles: CloudFiles.subtitles(files, in: drive))
        }
    }
}

struct PlaybackCatalog {
    let video: Video
    let client: CatalogClient
    let scope: String
    /// Cached once for the episode list, rather than walking it as the player controls redraw.
    let linesNamedAfterFirstEpisode: Set<String>
    /// Short labels (第1集) for lines whose episode names are file names, by episode id.
    var labels: [Episode.ID: String] = [:]
    /// Resolution and size read from file names (4K · 5.2G, #620), or their media badges, shown under the episodes, by
    /// episode id.
    var details: [Episode.ID: EpisodeFileInfo.Detail] = [:]
    var playlist: EpisodePlaylist { EpisodePlaylist(video.episodes) }
}

/// A subscription as iCloud sync keeps it: the entry and its place in the list.
struct SyncedSubscription: Codable, Equatable, Sendable {
    var entry: SubscriptionEntry
    var rank: Int
}

/// A subscription whose pre-import check found failed or unchecked items (#3216), held for the viewer to choose what
/// to import, on the page that asked (`presenter`) and only for the opening of the profile it was asked in (`origin`).
struct PendingImport: SubscriptionImportCheck.Held, Sendable {
    let id = UUID()
    let value: Subscription
    let report: SubscriptionImportCheck.Report
    let title: String
    let address: String
    let group: String?
    let presenter: UUID
    let origin: SubscriptionImportCheck.Origin
}
