import SwiftUI
import AVKit
import TVCore
import UniformTypeIdentifiers

@MainActor @Observable final class CatalogDanmakuModel: NSObject {
    private(set) var comments: [CatalogDanmakuComment] = []
    private(set) var track = ""
    private(set) var revision = UUID()
    var offset = 0.0
    var enabled = UserDefaults.standard.object(forKey: "danmakuEnabled") == nil ? true : UserDefaults.standard.bool(forKey: "danmakuEnabled") {
        didSet {
            guard enabled != oldValue, !synchronizingPreferences else { return }
            UserDefaults.standard.set(enabled, forKey: "danmakuEnabled")
            if !enabled { cancelAutomatic() }
            else if comments.isEmpty { resumeAutomatic() }
        }
    }
    var automatic = UserDefaults.standard.object(forKey: DanmakuService.automaticKey) == nil ? true : UserDefaults.standard.bool(forKey: DanmakuService.automaticKey) {
        didSet {
            guard automatic != oldValue, !synchronizingPreferences else { return }
            UserDefaults.standard.set(automatic, forKey: DanmakuService.automaticKey)
            if automatic { resumeAutomatic() } else { cancelAutomatic() }
        }
    }
    /// Applies to every track, Bilibili's own and live rooms included; the player's danmaku menu sets it too.
    var opacity = UserDefaults.standard.object(forKey: DanmakuStyle.opacityKey) as? Double ?? DanmakuStyle.standardOpacity {
        didSet { if opacity != oldValue { UserDefaults.standard.set(opacity, forKey: DanmakuStyle.opacityKey) } }
    }
    var fontSize = UserDefaults.standard.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize {
        didSet { if fontSize != oldValue { UserDefaults.standard.set(fontSize, forKey: DanmakuStyle.fontSizeKey) } }
    }
    private var generation = UUID()
    private var automaticTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var automaticContext: PlaybackHistoryContext?
    private var usesSourceComments = false
    /// The playing title's category from its source (`Video.category`), set before playback starts:
    /// with the source and line names it says whether this is a short drama (`DanmakuScope`, #11208).
    var titleCategory: String?
    /// The viewer's danmaku scope leaves this title out: nothing is matched for it and nothing shows,
    /// until a track is picked by hand for this play.
    private(set) var scopeExcluded = false
    var scopeAllowsComments: Bool { !scopeExcluded || manuallySelected }
    private func scopeExcludes(_ context: PlaybackHistoryContext?) -> Bool {
        let short = context.map {
            DanmakuScope.isShortDrama(sourceName: $0.sourceName, episodeFlag: $0.episodeFlag, category: titleCategory)
        } ?? false
        return !DanmakuScope.current().allows(isShortDrama: short)
    }
    private var allowsAutomatic = true
    private var manuallySelected = false
    private var selectedOverridesSource = false
    @ObservationIgnored private var currentResolver: DanmakuResolver?
    @ObservationIgnored private var synchronizingPreferences = false
    @ObservationIgnored private var preferences = Preferences.load()
    @ObservationIgnored private var preferencesTask: Task<Void, Never>?
    @ObservationIgnored private var retriesSavedPreferences = false
    private(set) var automaticState = "idle"
    private(set) var source = ""
    /// The platform's page the comments are of, when known (`BilibiliDanmakuTarget`).
    private(set) var page: URL?
    private(set) var fromCache = false
    var context: PlaybackHistoryContext? { automaticContext }
    private(set) var sourceCommentCount = 0
    private(set) var sourceCommentsCleared = false
    private(set) var sourceRevision = UUID()
    var sourceFeedSelected: Bool { sourceCommentCount > 0 && !overridesSourceComments }
    var showsSourceComments: Bool { sourceFeedSelected && !sourceCommentsCleared }
    var canRetry: Bool {
        context != nil || (sourceFeedSelected && sourceCommentsCleared)
    }

    func updateSourceCommentCount(_ count: Int) {
        if sourceCommentCount != count { sourceCommentCount = count }
    }

    /// Clearing the source's own comments is a reversible choice for this play only. Keep the original
    /// feed, including newly arriving live chat, without clearing any saved service match or changing preferences.
    func clearSourceComments() {
        guard showsSourceComments else { return }
        cancelAutomatic()
        sourceCommentsCleared = true
        sourceRevision = UUID()
    }

    /// Native source comments remain the default; an explicit service/platform or manual track takes priority.
    var overridesSourceComments: Bool { !comments.isEmpty && (manuallySelected || selectedOverridesSource) }

    private struct Preferences: Equatable {
        /// In the order automatic matching asks them (#1408); the first is the one the settings call the server.
        let servers: [String]
        var server: String { servers[0] }
        let preferredSource: DanmakuProvider
        let automatic: Bool
        let dmkuServer: String
        let officialLookup: Bool
        let scope: DanmakuScope
        /// A platform chosen in Settings replaces the source's own comments. A server added by hand no longer does: the
        /// source's own feed is asked first and the servers only when it has none (#4044).
        var overridesSource: Bool { preferredSource != .automatic }
        static func load() -> Self {
            let defaults = UserDefaults.standard
            return Self(servers: DanmakuService.servers(), preferredSource: DanmakuService.preferredSource(),
                        automatic: defaults.object(forKey: DanmakuService.automaticKey) == nil || defaults.bool(forKey: DanmakuService.automaticKey),
                        dmkuServer: defaults.string(forKey: "danmakuDmkuServer") ?? "https://dmku.hls.one/",
                        officialLookup: defaults.object(forKey: DanmakuService.officialLookupKey) == nil || defaults.bool(forKey: DanmakuService.officialLookupKey),
                        scope: DanmakuScope.current(defaults))
        }
        func resolver(server: String? = nil) -> DanmakuResolver {
            DanmakuResolver(dandanServer: server ?? self.server,
                            dmkuServer: URL(string: dmkuServer) ?? URL(string: "https://dmku.hls.one/")!,
                            officialLookup: officialLookup, preferredSource: preferredSource)
        }
        func chain() -> DanmakuChain { DanmakuChain(servers.map { resolver(server: $0) }) }
    }

    override init() {
        super.init()
        // Selector observers are weak: Settings must not keep a closed playback session alive.
        NotificationCenter.default.addObserver(self, selector: #selector(serviceChanged), name: DanmakuService.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    @objc nonisolated private func serviceChanged() {
        Task { @MainActor [weak self] in self?.schedulePreferencesRefresh(retry: true) }
    }
    @objc nonisolated private func defaultsChanged() {
        Task { @MainActor [weak self] in self?.schedulePreferencesRefresh() }
    }
    private func schedulePreferencesRefresh(retry: Bool = false) {
        retriesSavedPreferences = retriesSavedPreferences || retry
        preferencesTask?.cancel()
        // Saving updates several keys and posts a service notification. Treat that as one change.
        preferencesTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self else { return }
            let retry = self.retriesSavedPreferences
            self.retriesSavedPreferences = false; self.preferencesTask = nil
            self.refreshPreferences(retry: retry)
        }
    }
    private func refreshPreferences(retry: Bool = false) {
        let defaults = UserDefaults.standard
        let updated = Preferences.load(), previous = preferences
        preferences = updated
        let wasEnabled = enabled
        synchronizingPreferences = true
        enabled = defaults.object(forKey: "danmakuEnabled") == nil || defaults.bool(forKey: "danmakuEnabled")
        automatic = updated.automatic
        opacity = defaults.object(forKey: DanmakuStyle.opacityKey) as? Double ?? DanmakuStyle.standardOpacity
        fontSize = defaults.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize
        synchronizingPreferences = false
        if updated.scope != previous.scope {
            scopeExcluded = scopeExcludes(automaticContext)
            if scopeExcluded { cancelAutomatic() }
            else if comments.isEmpty { resumeAutomatic() }
        }
        let serviceChanged = updated.servers != previous.servers || updated.preferredSource != previous.preferredSource
            || updated.dmkuServer != previous.dmkuServer || updated.officialLookup != previous.officialLookup
        if serviceChanged || (retry && automatic) {
            cancelAutomatic()
            if retry, let context = automaticContext {
                let chain = updated.chain()
                chain.forget(context); chain.forgetUnreachableServers()
            }
            resetComments(); resumeAutomatic()
        } else if (wasEnabled && !enabled) || (previous.automatic && !automatic) {
            // Only when one was just switched off: any other key changing (a display setting, a system write) must
            // not cancel an episode being loaded by hand while matching is off, or reset its state to idle.
            cancelAutomatic()
        } else if ((enabled && !wasEnabled) || (automatic && !previous.automatic)) && comments.isEmpty {
            resumeAutomatic()
        }
    }

    @ObservationIgnored private var renderedKey: String?
    @ObservationIgnored private var rendered: [Danmaku] = []
    var renderedRevision: String { "\(revision):\(offset)" }
    var renderedComments: [Danmaku] {
        let key = renderedRevision
        if renderedKey != key {
            renderedKey = key
            rendered = comments.map { comment in
                Danmaku(time: max(0, comment.time + offset),
                    position: comment.mode == .top ? .top : comment.mode == .bottom ? .bottom : .scroll,
                    color: comment.color, text: comment.text)
            }
        }
        return rendered
    }

    /// What the video page's TMDB match says about the title (`DanmakuQuery.Hint`), read as matching starts.
    @ObservationIgnored private var hint: (@Sendable () async -> DanmakuQuery.Hint?)?
    /// The last one read: a show's next episode asks with it too (`prefetch`).
    @ObservationIgnored private var lastHint: DanmakuQuery.Hint?

    /// The names automatic matching asks for (`DanmakuQuery`), with the file's name for a server's match. A show
    /// picked by hand under its names as they were (before they were read) keeps them, so the pick is still followed.
    nonisolated static func matching(_ context: PlaybackHistoryContext, hint: DanmakuQuery.Hint?, chain: DanmakuChain) -> (context: PlaybackHistoryContext, lookup: DanmakuResolver.Lookup) {
        let query = DanmakuQuery(context, hint: hint)
        let asked = query.context(context)
        // A drive's folder may name no work ("Season 1"): then only the file's name is matched.
        let lookup = DanmakuResolver.Lookup(fileName: query.fileName, searchesTitle: context.sourceKey != CloudFiles.sourceKey || query.hasTitle)
        if asked != context, chain.hasPick(for: context), !chain.hasPick(for: asked) {
            // Picked before TMDB's title was known: the names read without it hold the pick too, with the episode's
            // number, which the file's own name may not give as it is (#9654).
            let unhinted = DanmakuQuery(context).context(context)
            return (chain.hasPick(for: unhinted) ? unhinted : context, lookup)
        }
        return (asked, lookup)
    }

    func startAutomatic(_ context: PlaybackHistoryContext?, usesSourceComments: Bool = false, allowsAutomatic: Bool = true,
                        hint: (@Sendable () async -> DanmakuQuery.Hint?)? = nil) {
        cancelAutomatic()
        automaticContext = context
        self.usesSourceComments = usesSourceComments
        self.allowsAutomatic = allowsAutomatic
        self.hint = hint
        // Resolve using preferences now, including when an episode starts after Settings was changed.
        let settings = Preferences.load()
        preferences = settings
        synchronizingPreferences = true; automatic = settings.automatic; synchronizingPreferences = false
        scopeExcluded = scopeExcludes(context)
        guard let context, enabled, allowsAutomatic, comments.isEmpty, !scopeExcluded else { return }
        // A show matched by hand keeps that match for its next episodes, with automatic matching off or over the
        // source's own comments too; then only the pick is followed and nothing is searched. Before, only the episode
        // picked had comments (#963).
        let searches = automatic && (!usesSourceComments || settings.overridesSource)
        let chain = settings.chain()
        let known = Self.matching(context, hint: lastHint, chain: chain).context
        guard searches || chain.hasPick(for: context) || chain.hasPick(for: known) else { return }
        currentResolver = nil
        let active = generation
        automaticState = "searching"
        automaticTask = Task { [weak self] in
            do {
                let hinted = await hint?()
                try Task.checkCancellation()
                let (asked, lookup) = Self.matching(context, hint: hinted, chain: chain)
                // A hand pick from here on is kept under the names asked for, so the next episode follows it.
                if let self {
                    guard self.generation == active else { return }
                    self.automaticContext = asked; self.lastHint = hinted
                } else { return }
                let result = try await chain.resolve(asked, first: settings.overridesSource ? nil : CatPawDanmaku.comments,
                                                     savedOnly: !searches, lookup: lookup)
                try Task.checkCancellation()
                guard let self, self.generation == active, self.enabled, self.automatic || !searches, Preferences.load() == settings else { return }
                self.comments = result.comments
                self.track = result.track; self.source = result.source; self.page = result.page; self.fromCache = result.cached
                self.manuallySelected = !searches; self.selectedOverridesSource = settings.overridesSource
                self.offset = 0; self.revision = UUID(); self.automaticState = result.state
                self.automaticTask = nil
            } catch {
                guard let self, self.generation == active else { return }
                // Optional overlay failures never interrupt video playback or show alerts.
                self.automaticState = error is CancellationError ? "idle" : "unavailable"
                self.automaticTask = nil
            }
        }
    }

    private func resumeAutomatic() {
        startAutomatic(automaticContext, usesSourceComments: usesSourceComments, allowsAutomatic: allowsAutomatic, hint: hint)
    }
    /// The source's own comment feed answered none: the episode is matched as one without a feed is (#4044). Matching
    /// started knowing only that a feed exists, so before it stayed off for the episode, said "idle", and Retry asked
    /// nothing (#7760).
    func sourceCommentsMissing() {
        guard usesSourceComments else { return }
        usesSourceComments = false
        if comments.isEmpty { resumeAutomatic() }
    }
    private func cancelAutomatic() {
        generation = UUID(); automaticTask?.cancel(); automaticTask = nil; prefetchTask?.cancel(); prefetchTask = nil; automaticState = "idle"
    }

    func prefetch(_ context: PlaybackHistoryContext?) {
        prefetchTask?.cancel()
        let settings = Preferences.load()
        guard let context, settings.automatic, enabled, allowsAutomatic, !scopeExcludes(context),
              !usesSourceComments || settings.overridesSource else { return }
        let active = generation, ticket = MediaCache.shared.ticket()
        let automaticTask = automaticTask, chain = settings.chain()
        prefetchTask = Task { [weak self] in
            await automaticTask?.value
            guard !Task.isCancelled, self?.generation == active, self?.comments.isEmpty == false else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self?.generation == active, Preferences.load() == settings else { return }
            // The hint the episode playing read, once its matching is done.
            let (asked, lookup) = Self.matching(context, hint: self?.lastHint, chain: chain)
            _ = try? await chain.resolve(asked, ticket: ticket, first: settings.overridesSource ? nil : CatPawDanmaku.comments, lookup: lookup)
        }
    }

    func retryAutomatic() {
        // A source feed was cleared by hand: restore it rather than forgetting an unrelated saved match.
        if sourceFeedSelected, sourceCommentsCleared {
            sourceCommentsCleared = false
            sourceRevision = UUID()
            return
        }
        let chain = Preferences.load().chain()
        if let context = automaticContext { chain.forget(context) }
        chain.forgetUnreachableServers()
        cancelAutomatic(); resetComments(); resumeAutomatic()
    }

    func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime, client: CatalogDanmakuClient, siblings: [CatalogDanmakuEpisode] = []) async throws {
        let settings = Preferences.load(), resolver = settings.resolver(server: client.server.absoluteString)
        let active = generation
        let onPlatform = OfficialDanmakuCatalog.isPlatformWork(anime)
        let comments: [CatalogDanmakuComment]
        if onPlatform {
            guard let page = episode.url else { throw TVError.invalidURL }
            comments = try await resolver.comments(page: page.absoluteString).comments
        } else { comments = try await client.comments(episode) }
        try Task.checkCancellation()
        guard generation == active, Preferences.load() == settings else { throw CancellationError() }
        guard !comments.isEmpty else { throw TVError.unsupported(L10n.text("No danmaku found. Try another title or server.")) }
        cancelAutomatic()
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0) } ?? MediaCache.shared.ticket()
        self.comments = comments; track = anime.title + " · " + episode.title; page = episode.url
        let platform = episode.source.isEmpty ? anime.source : episode.source
        source = platform.isEmpty ? L10n.text("Danmaku Service") : episode.source.isEmpty ? anime.sourceTitle : episode.sourceTitle
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        cacheCurrent(resolver: resolver, ticket: ticket)
        // A drive file's names as the services are asked for them (`DanmakuQuery`) can differ
        // from the folder's own — a folder called "Season 1" names no work, so the file's name
        // is read instead. The pick is remembered under both, or the next episode, matched
        // under the read names, never found it and had to be picked by hand again (#9654).
        let contexts = automaticContext.map { context -> [PlaybackHistoryContext] in
            let asked = DanmakuQuery(context).context(context)
            return asked.videoName == context.videoName && asked.year == context.year ? [context] : [context, asked]
        } ?? []
        for context in contexts where !siblings.isEmpty && !resolver.isCustomServer {
            // A platform's own show: its next episodes are read from that show's list.
            if onPlatform {
                resolver.remember(.picked(anime, episodes: siblings, for: context), for: context, ticket: ticket, picked: true)
                continue
            }
            // The official server: saved as Dandanplay's, which is where automatic matching looks for (and first asks)
            // a title already matched there. Saved under the platform instead, the next episode searched again.
            resolver.remember(DanmakuMapping(provider: "dandan", title: context.videoName, year: context.year,
                tracks: siblings.map { DanmakuTrack(number: CatalogDanmakuMatcher.episodeNumber($0.title), title: $0.title, id: $0.id) }),
                for: context, ticket: ticket, picked: true)
        }
        for context in contexts where !siblings.isEmpty && resolver.isCustomServer {
            let provider = DanmakuProvider(source: platform)
            let selectedTracks = siblings.filter { sibling in
                let siblingSource = sibling.source.isEmpty ? anime.source : sibling.source
                return provider == .automatic ? siblingSource == platform : DanmakuProvider(source: siblingSource) == provider
            }
            resolver.remember(DanmakuMapping(provider: provider == .automatic ? platform : provider.rawValue,
                title: context.videoName, year: context.year,
                tracks: selectedTracks.map { DanmakuTrack(number: $0.episodeNumber ?? CatalogDanmakuMatcher.episodeNumber($0.title),
                    title: $0.title, page: $0.url, id: $0.id, source: $0.source) }, animeID: anime.id, source: platform),
                for: context, ticket: ticket, picked: true)
        }
        for context in contexts where !siblings.isEmpty {
            // Picked on this server: one picked on another before no longer goes first (`DanmakuChain`).
            for other in settings.chain().resolvers where other.dandanServer != resolver.dandanServer { other.forgetPick(context) }
        }
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }

    /// What is loaded or why nothing is, for the sheet, the Apple TV's tab and the player panel's row.
    var status: String {
        if scopeExcluded && !manuallySelected {
            return L10n.text("Off for this kind of video (Settings \u{203A} Danmaku). Finding danmaku by hand still shows it.")
        }
        if showsSourceComments { return L10n.text("Loaded %lld comments", sourceCommentCount) }
        if sourceFeedSelected && automaticState != "searching" { return L10n.text("Automatic matching is idle.") }
        return switch automaticState {
        case "searching": L10n.text("Finding matching danmaku…")
        case "loaded": L10n.text("Loaded %lld comments", comments.count)
        case "unmatched": L10n.text("No matching episode has comments.")
        case "unavailable": L10n.text("Danmaku services are temporarily unavailable. Video playback is unaffected.")
        default: L10n.text("Automatic matching is idle.")
        }
    }

    /// Comments for an episode page the viewer pasted, from `server` (#1089).
    func load(page: String, server: String) async throws {
        let settings = Preferences.load(), resolver = settings.resolver(server: server)
        let active = generation
        let result = try await resolver.comments(page: page)
        try Task.checkCancellation()
        guard generation == active, Preferences.load() == settings else { throw CancellationError() }
        guard !result.comments.isEmpty else { throw TVError.unsupported(L10n.text("No comments were found for this link.")) }
        cancelAutomatic()
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0) } ?? MediaCache.shared.ticket()
        comments = result.comments; track = result.track; source = result.source; self.page = result.page
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        cacheCurrent(resolver: resolver, ticket: ticket)
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }

    func clear(keepingContext: Bool = false) {
        cancelAutomatic()
        if keepingContext, let context = automaticContext {
            // Cleared by hand: the show's next episodes no longer follow the pick either, on any server.
            let chain = Preferences.load().chain()
            chain.forget(context); chain.forgetPick(context)
            currentResolver?.forget(context); currentResolver?.forgetPick(context)
        }
        if !keepingContext {
            automaticContext = nil; usesSourceComments = false; allowsAutomatic = true; scopeExcluded = false; titleCategory = nil
            sourceCommentCount = 0; sourceCommentsCleared = false; sourceRevision = UUID()
        }
        resetComments()
    }
    private func resetComments() {
        comments = []; track = ""; source = ""; page = nil; fromCache = false; offset = 0; revision = UUID()
        manuallySelected = false; selectedOverridesSource = false; currentResolver = nil
    }

    func importFile(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= CatalogDanmakuParser.maximumBytes else { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
        let parsed = try CatalogDanmakuParser.parse(Data(contentsOf: url, options: .mappedIfSafe))
        guard !parsed.isEmpty else { throw TVError.unsupported(L10n.text("No matching episode has comments.")) }
        cancelAutomatic()
        comments = parsed; track = url.deletingPathExtension().lastPathComponent
        source = L10n.text("Imported file"); page = nil; fromCache = false; manuallySelected = true; selectedOverridesSource = true
        let resolver = Preferences.load().resolver(); currentResolver = resolver; cacheCurrent(resolver: resolver)
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
    }
    private func cacheCurrent(resolver: DanmakuResolver, ticket: MediaCache.Ticket? = nil) {
        guard let context = automaticContext, !comments.isEmpty else { return }
        resolver.cache(AutomaticDanmakuResult(comments: comments, track: track, source: source, state: "loaded", page: page),
                       for: context, ticket: ticket ?? MediaCache.shared.ticket())
    }
}

#if !os(tvOS)
/// The way to the danmaku sheet from the player: what is loaded now, then finding another. A live room has nothing to
/// find, so its row leads to the settings alone. A view of its own, so a match coming in redraws only the row.
struct DanmakuFindButton: View {
    let session: PlaybackSession
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if session.isLive {
                Label(L10n.text("Danmaku Settings…"), menuIcon: "slider.horizontal.3")
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("Find Danmaku…"))
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .accessibilityIdentifier("player.panel.danmakuStatus")
                    }
                } icon: { MenuIcon.image("magnifyingglass") }
            }
        }
        .accessibilityIdentifier("player.panel.findDanmaku")
    }
    private var detail: String {
        let model = session.catalogDanmaku
        guard !model.sourceFeedSelected, !model.track.isEmpty else { return model.status }
        return [model.status, model.source].filter { !$0.isEmpty }.joined(separator: " · ") + "\n" + model.track
    }
}
#endif

/// Finding comments by hand over the playing video. On Apple TV it opens from the player's Danmaku menu (#1089).
struct CatalogDanmakuSettingsView: View {
    let model: CatalogDanmakuModel
    let channelName: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DanmakuService.serverKey) private var server = CatalogDanmakuClient.defaultServer
    @AppStorage(DanmakuService.preferredSourceKey) private var preferredSource = ""
    @State private var keyword = ""
    @State private var animes: [CatalogDanmakuAnime] = []
    @State private var episodes: [CatalogDanmakuEpisode] = []
    @State private var selectedAnime: CatalogDanmakuAnime?
    @State private var busy = false
    @State private var searched = false
    /// The episodes a platform's search already listed, by the work's id.
    @State private var listed: [String: [CatalogDanmakuEpisode]] = [:]
    @AppStorage(DanmakuService.officialLookupKey) private var officialLookup = true
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var workGeneration = UUID()
    @State private var showsImporter = false
    /// The servers in Settings, and the one searched here (#1408).
    @State private var servers = DanmakuService.servers()
    @State private var searchServer = DanmakuService.servers()[0]
    @State private var link = ""
    #if os(tvOS)
    /// The field takes an episode page's address instead of a title.
    @State private var usesLink = false
    @FocusState private var focusedTile: String?
    #endif

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        tvPanel
        #else
        form
        #endif
    }

    #if os(tvOS)
    /// The player's Find Danmaku tab: a strip of two rows as tall as the Episodes tab's, so nothing is cut off at its foot.
    /// What is loaded and the search above; below, what was found, or the loaded comments' timing.
    private var tvPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.sourceFeedSelected || model.track.isEmpty ? L10n.text("Danmaku") : model.track).font(.system(size: 29, weight: .semibold))
                    Text(model.status).font(.system(size: 23)).foregroundStyle(.white.opacity(0.8)).accessibilityIdentifier("danmaku.status")
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if usesLink {
                        TextField(L10n.text("Episode page address"), text: $link)
                            .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                            .onSubmit { loadLink() }.accessibilityIdentifier("danmaku.link")
                    } else {
                        TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                    }
                }
                .font(.system(size: 26)).frame(width: 520)
                if usesLink {
                    capsule(L10n.text("Load from Link")) { loadLink() }.accessibilityIdentifier("danmaku.link.load")
                } else {
                    capsule(L10n.text("Search")) { search() }.focused($focusedTile, equals: "danmaku.search").accessibilityIdentifier("danmaku.search")
                }
                if servers.count > 1 {
                    // Steps through the servers in place: a list pushed over the player closed the whole panel (#3647).
                    capsule(DanmakuService.title(for: searchServer)) {
                        searchServer = servers[((servers.firstIndex(of: searchServer) ?? 0) + 1) % servers.count]
                    }
                    .frame(maxWidth: 300).fixedSize()
                    .accessibilityLabel(L10n.text("Search On")).accessibilityValue(DanmakuService.title(for: searchServer))
                    .accessibilityIdentifier("danmaku.searchServer")
                }
                capsule(usesLink ? L10n.text("Video title") : L10n.text("Episode Link")) { cancelWork(); error = nil; usesLink.toggle() }
            }
            .padding(.horizontal, 40).frame(height: 72)
            .focusSection()
            tvResults.frame(maxWidth: .infinity, alignment: .leading).frame(height: 88).focusSection()
        }
        .padding(.vertical, 18)
        // Down from the tab starts at Search, or at what was found.
        .defaultFocus($focusedTile, tvTarget ?? (animes.first.map { "danmaku.anime." + $0.id } ?? "danmaku.search"))
        .tvPlayerStrip()
    }

    @ViewBuilder private var tvResults: some View {
        if let error {
            tvNote(error)
        } else if let anime = selectedAnime {
            tvTiles(episodes.map { episode in
                TVTile(id: "danmaku.episode." + episode.id, title: episode.title, detail: episode.sourceTitle) { load(episode, anime: anime) }
            }, back: L10n.text("Back to search results")) { cancelWork(); selectedAnime = nil; episodes = [] }
        } else if !animes.isEmpty {
            tvTiles(animes.map { anime in
                TVTile(id: "danmaku.anime." + anime.id, title: anime.title, detail: animeDetails(anime)) { select(anime) }
            }, back: L10n.text("Close")) { resetSearch() }
        } else if busy {
            HStack(spacing: 18) { ProgressView(); Text(L10n.text("Loading…")).font(.system(size: 25)) }.padding(.horizontal, 40)
        } else if searched {
            tvNote(L10n.text("No danmaku found. Try another title or server."))
        } else if model.showsSourceComments {
            HStack(spacing: 28) {
                capsule(L10n.text("Clear Danmaku")) { cancelWork(); model.clearSourceComments() }
            }
            .padding(.horizontal, 40)
        } else if !model.track.isEmpty && !model.sourceFeedSelected {
            HStack(spacing: 14) {
                capsule(L10n.text("Advance 5 s")) { shift(by: -5) }
                capsule(L10n.text("Advance 0.5 s")) { shift(by: -0.5) }
                Text(String(format: "%+.1f", model.offset)).font(.system(size: 27, weight: .semibold)).monospacedDigit().frame(width: 110)
                    .accessibilityLabel(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                capsule(L10n.text("Delay 0.5 s")) { shift(by: 0.5) }
                capsule(L10n.text("Delay 5 s")) { shift(by: 5) }
                capsule(L10n.text("Reset Timing")) { model.offset = 0 }
                Spacer(minLength: 0)
                capsule(L10n.text("Clear Danmaku")) { cancelWork(); model.clear(keepingContext: true) }
            }
            .padding(.horizontal, 40)
        } else {
            HStack(spacing: 28) {
                capsule(L10n.text("Retry automatic matching")) { cancelWork(); model.retryAutomatic() }.disabled(!model.canRetry)
                Text(usesLink
                     ? L10n.text("Paste the episode's page from iQIYI, Tencent Video, Youku, Mango TV or Bilibili. The link is sent to the selected danmaku service to fetch its comments.")
                     : searchNote)
                    .font(.system(size: 23)).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
            }
            .padding(.horizontal, 40)
        }
    }

    private struct TVTile: Identifiable { let id: String, title: String, detail: String, action: () -> Void }

    private func tvTiles(_ tiles: [TVTile], back: String, close: @escaping () -> Void) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 20) {
                    Button(action: close) { Image(systemName: "chevron.backward").font(.system(size: 28, weight: .semibold)).frame(width: 44, height: 80) }
                        .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: false)).accessibilityLabel(back)
                    ForEach(tiles) { tile in
                        Button { if !busy { tile.action() } } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tile.title).font(.system(size: 26, weight: .medium))
                                if !tile.detail.isEmpty { Text(tile.detail).font(.system(size: 21)).opacity(0.7) }
                            }
                            .lineLimit(1).frame(minWidth: 160, maxWidth: 460, alignment: .leading).fixedSize().frame(height: 80)
                        }
                        .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: false))
                        .focused($focusedTile, equals: tile.id).id(tile.id).accessibilityIdentifier(tile.id)
                    }
                }
                .padding(.horizontal, 40)
            }
            .scrollClipDisabled()
            // The remote goes straight to what was found: the show's episode playing now, or the first tile.
            .task(id: tiles.first?.id) {
                guard let target = tvTarget ?? tiles.first?.id else { return }
                proxy.scrollTo(target, anchor: .center)
                try? await Task.sleep(for: .milliseconds(80))
                focusedTile = target
            }
        }
    }
    private var tvTarget: String? {
        playing.map { "danmaku.episode." + $0.id }
    }
    private func tvNote(_ text: String) -> some View {
        HStack(spacing: 28) {
            capsule(L10n.text("Close")) { resetSearch() }
            Text(text).font(.system(size: 25)).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
        }
        .padding(.horizontal, 40)
    }
    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1) }.buttonStyle(TVEpisodePlateStyle(selected: false, capsule: true)).fixedSize()
    }
    #else
    private var form: some View {
        @Bindable var model = model
        return NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        Text(model.status).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("danmaku.status")
                        Button(L10n.text("Retry automatic matching")) { cancelWork(); model.retryAutomatic() }.disabled(!model.canRetry)
                        if model.showsSourceComments {
                            Button(L10n.text("Clear Danmaku"), role: .destructive) { cancelWork(); model.clearSourceComments() }
                        } else if !model.track.isEmpty && !model.sourceFeedSelected {
                            Text(model.track).font(.subheadline)
                            Text(model.source + (model.fromCache ? " · " + L10n.text("From local cache") : "")).font(.caption).foregroundStyle(.secondary)
                            Text(L10n.text("Loaded %lld comments", model.comments.count)).foregroundStyle(.secondary)
                            Stepper(value: $model.offset, in: -300...300, step: 0.5) {
                                Text(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                            }
                            // In an iOS Form a row whose HStack holds several Buttons is one tappable row:
                            // tapping any of them fired every Button in it, so a single tap added both 5 s and
                            // 0.5 s (+/-5.5 s) instead of the one pressed (#6882). Borderless gives each Button
                            // its own hit target and keeps its accent colour; the TV and the Mac never merged them.
                            HStack {
                                Button(L10n.text("Advance 5 s")) { shift(by: -5) }
                                Button(L10n.text("Advance 0.5 s")) { shift(by: -0.5) }
                            }
                            #if os(iOS)
                            .buttonStyle(.borderless)
                            #endif
                            HStack {
                                Button(L10n.text("Delay 0.5 s")) { shift(by: 0.5) }
                                Button(L10n.text("Delay 5 s")) { shift(by: 5) }
                                Button(L10n.text("Reset Timing")) { model.offset = 0 }.disabled(model.offset == 0)
                            }
                            #if os(iOS)
                            .buttonStyle(.borderless)
                            #endif
                            Text(L10n.text("A positive offset shows comments later. Playback controls stay available."))
                                .font(.caption).foregroundStyle(.secondary)
                            Button(L10n.text("Clear Danmaku"), role: .destructive) { cancelWork(); model.clear(keepingContext: true) }
                        }
                    } header: { Text(L10n.text("Current Danmaku")) }
                    Section {
                        if servers.count > 1 {
                            Picker(L10n.text("Search On"), selection: $searchServer) {
                                ForEach(servers, id: \.self) { Text(DanmakuService.title(for: $0)).tag($0) }
                            }
                            .accessibilityIdentifier("danmaku.searchServer")
                        }
                        HStack {
                            TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                            Button(L10n.text("Search")) { search() }.disabled(busy || keyword.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("danmaku.search")
                        }
                        if busy { ProgressView(L10n.text("Loading…")) }
                        if let error { Text(error).foregroundStyle(.red).font(.callout) }
                        if let anime = selectedAnime {
                            Button(L10n.text("Back to search results")) { cancelWork(); selectedAnime = nil; episodes = []; error = nil }
                            Text(anime.title).font(.headline)
                            Text(animeDetails(anime)).font(.caption).foregroundStyle(.secondary)
                            ForEach(episodes, id: \.self) { episode in
                                Button { load(episode, anime: anime) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(episode.title).fontWeight(episode == playing ? .semibold : nil)
                                        if episode == playing { Text(L10n.text("Now Playing")).font(.caption).foregroundStyle(.tint) }
                                        if !episode.source.isEmpty { Text(episode.sourceTitle).font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                .disabled(busy).accessibilityIdentifier("danmaku.episode." + episode.id).id(episode.id)
                            }
                        } else {
                            ForEach(animes, id: \.self) { anime in
                                Button { select(anime) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(anime.title)
                                        Text(animeDetails(anime)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.disabled(busy).accessibilityIdentifier("danmaku.anime." + anime.id)
                            }
                            if searched && animes.isEmpty && !busy && error == nil {
                                Text(L10n.text("No danmaku found. Try another title or server.")).foregroundStyle(.secondary)
                            }
                        }
                    } header: { Text(L10n.text("Find Danmaku")) }
                      footer: { Text(searchNote) }
                    Section {
                        TextField(L10n.text("Episode page address"), text: $link)
                            .autocorrectionDisabled()
                            #if !os(macOS)
                            .textInputAutocapitalization(.never).keyboardType(.URL)
                            #endif
                            .onSubmit { loadLink() }
                            .accessibilityIdentifier("danmaku.link")
                        Button(L10n.text("Load from Link")) { loadLink() }
                            .disabled(busy || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("danmaku.link.load")
                    } header: { Text(L10n.text("Episode Link")) }
                      footer: { Text(L10n.text("Paste the episode's page from iQIYI, Tencent Video, Youku, Mango TV or Bilibili. The link is sent to the selected danmaku service to fetch its comments.")) }
                    Section {
                        Button(L10n.text("Import Danmaku File")) { showsImporter = true }.disabled(busy)
                    } footer: { Text(L10n.text("Import Bilibili XML or Dandanplay JSON from Files. Imported comments do not require a network connection.")) }
                    Section {
                        NavigationLink {
                            Form { DanmakuServiceSettings() }.formStyle(.grouped).navigationTitle(L10n.text("Danmaku Settings"))
                        } label: { Label(L10n.text("Danmaku Settings"), menuIcon: "slider.horizontal.3") }
                        .accessibilityIdentifier("danmaku.settings")
                    }
                }
                // A long show opens at the episode playing.
                .task(id: selectedAnime) {
                    guard let playing, episodes.count > 8 else { return }
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(playing.id, anchor: .center) }
                }
                // Grouped forms scroll on Mac, including a show with thousands of episodes.
                .formStyle(.grouped)
                .navigationTitle(L10n.text("Danmaku"))
                // The remote's Back closes it on Apple TV.
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
                #if DEBUG
                .task {
                    let pick = UserDefaults.standard.integer(forKey: "qaDanmakuSearch")
                    guard pick > 0 else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    search(); await work?.value
                    guard animes.indices.contains(pick - 1) else { return }
                    select(animes[pick - 1]); await work?.value
                    try? await Task.sleep(for: .seconds(1))
                    if playing == nil, let last = episodes.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                #endif
            }
        }
    }
    #endif

    var body: some View {
        page
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 500, idealHeight: 640)
        #endif
        .onAppear { keyword = CatalogDanmakuMatcher.searchTitle(channelName.components(separatedBy: " · ").first ?? channelName, year: model.context?.year) }
        .onDisappear { cancelWork() }
        .onChange(of: server) { _, _ in resetSearch() }
        .onChange(of: preferredSource) { _, _ in resetSearch() }
        .onChange(of: searchServer) { _, _ in resetSearch() }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers()
            if !servers.contains(searchServer) { searchServer = servers[0] }
            resetSearch()
        }
        #if !os(tvOS)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.xml, .json]) { result in
            do { try model.importFile(result.get()); dismiss() }
            catch { self.error = error.localizedDescription }
        }
        #endif
    }

    private var source: DanmakuProvider { DanmakuProvider(rawValue: preferredSource) ?? .automatic }
    private func animeDetails(_ anime: CatalogDanmakuAnime) -> String {
        let platform = anime.source.isEmpty ? L10n.text("Unknown Source") : anime.sourceTitle
        return ([platform, anime.year ?? L10n.text("Unknown Year"), anime.type]).filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The built-in service searches iQIYI and Tencent Video too, unless looking episodes up there is turned off.
    private var searchesPlatforms: Bool { searchServer == CatalogDanmakuClient.defaultServer && officialLookup }
    private var searchNote: String {
        searchesPlatforms
            ? L10n.text("Search sends only the title to Dandanplay, iQIYI and Tencent Video. Choose the correct season and episode; some videos have no comments.")
            : L10n.text("Search sends only the title to the selected danmaku service. Choose the correct season and episode; some videos have no comments.")
    }
    /// The episode playing, among those of the show picked.
    private var playing: CatalogDanmakuEpisode? {
        guard let anime = selectedAnime else { return nil }
        if let context = model.context, let episode = DanmakuMapping.playing(anime, episodes: episodes, for: context) { return episode }
        guard let name = channelName.components(separatedBy: " · ").dropFirst().last,
              let number = CatalogDanmakuMatcher.explicitEpisodeNumber(name) ?? CatalogDanmakuMatcher.episodeNumber(name) else { return nil }
        return episodes.first { ($0.episodeNumber ?? CatalogDanmakuMatcher.episodeNumber($0.title)) == number }
    }
    private func shift(by seconds: Double) { model.offset = min(300, max(-300, model.offset + seconds)) }
    private func cancelWork() { workGeneration = UUID(); work?.cancel(); work = nil; busy = false }
    private func resetSearch() {
        cancelWork(); animes = []; episodes = []; selectedAnime = nil; searched = false; error = nil
    }
    private func perform(onSuccess: (@MainActor () -> Void)? = nil, _ operation: @escaping @MainActor () async throws -> Void) {
        cancelWork(); busy = true; error = nil
        let active = workGeneration
        work = Task { @MainActor in
            defer { if workGeneration == active { busy = false; work = nil } }
            do {
                try Task.checkCancellation()
                try await operation()
                if !Task.isCancelled, workGeneration == active { onSuccess?() }
            } catch {
                if !Task.isCancelled, workGeneration == active, !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                    self.error = error.localizedDescription
                }
            }
        }
    }
    private func search() {
        guard !busy else { return }
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        selectedAnime = nil; episodes = []; animes = []; searched = true
        let address = searchServer, source = source
        perform {
            let onPlatforms = searchesPlatforms
            // The platforms' own shows go first: Dandanplay lists little besides anime (#8962). One of the two failing
            // or finding nothing leaves the other's results.
            async let platforms = onPlatforms ? OfficialDanmakuCatalog().search(typed: query, source: source) : []
            async let server = CatalogDanmakuClient(address: address).search(typed: query, source: source)
            var failure: (any Error)?, works: [OfficialDanmakuCatalog.Work] = [], others: [CatalogDanmakuAnime] = []
            do { works = try await platforms } catch { failure = error }
            do { others = try await server } catch { failure = error }
            try Task.checkCancellation()
            if works.isEmpty, others.isEmpty, let failure { throw failure }
            listed = Dictionary(works.compactMap { work in work.episodes.map { (work.anime.id, $0) } }, uniquingKeysWith: { first, _ in first })
            animes = works.map(\.anime) + others
        }
    }
    private func select(_ anime: CatalogDanmakuAnime) {
        let address = searchServer
        perform {
            let results: [CatalogDanmakuEpisode]
            if let known = listed[anime.id] { results = known }
            else if OfficialDanmakuCatalog.isPlatformWork(anime) { results = try await OfficialDanmakuCatalog().episodes(of: anime) }
            else { results = try await CatalogDanmakuClient(address: address).episodes(anime) }
            try Task.checkCancellation(); episodes = results; selectedAnime = anime
            if results.isEmpty { error = L10n.text("No danmaku found. Try another title or server.") }
        }
    }
    private func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime) {
        let address = searchServer
        perform(onSuccess: finish) {
            try await model.load(episode, anime: anime, client: CatalogDanmakuClient(address: address), siblings: episodes)
        }
    }
    /// Comments chosen by hand are in: the sheet closes; the Apple TV's tab goes on to their timing.
    private func finish() {
        #if os(tvOS)
        resetSearch()
        #else
        dismiss()
        #endif
    }
    private func loadLink() {
        guard !busy else { return }
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines), server = searchServer
        guard !text.isEmpty else { return }
        perform(onSuccess: finish) { try await model.load(page: text, server: server) }
    }
}
