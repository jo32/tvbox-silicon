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
    @ObservationIgnored private var manualWrite: Task<Void, Never>?
    private var automaticContext: PlaybackHistoryContext?
    private var usesSourceComments = false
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
    private(set) var fromCache = false
    var context: PlaybackHistoryContext? { automaticContext }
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
        /// A platform chosen in Settings replaces the source's own comments. A server added by hand no longer does: the
        /// source's own feed is asked first and the servers only when it has none (#4044).
        var overridesSource: Bool { preferredSource != .automatic }
        static func load() -> Self {
            let defaults = UserDefaults.standard
            return Self(servers: DanmakuService.servers(), preferredSource: DanmakuService.preferredSource(),
                        automatic: defaults.object(forKey: DanmakuService.automaticKey) == nil || defaults.bool(forKey: DanmakuService.automaticKey),
                        dmkuServer: defaults.string(forKey: "danmakuDmkuServer") ?? "https://dmku.hls.one/",
                        officialLookup: defaults.object(forKey: DanmakuService.officialLookupKey) == nil || defaults.bool(forKey: DanmakuService.officialLookupKey))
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
        if asked != context, chain.hasPick(for: context), !chain.hasPick(for: asked) { return (context, lookup) }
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
        guard let context, enabled, allowsAutomatic, comments.isEmpty else { return }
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
                self.track = result.track; self.source = result.source; self.fromCache = result.cached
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
        guard let context, settings.automatic, enabled, allowsAutomatic,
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
        let chain = Preferences.load().chain()
        if let context = automaticContext { chain.forget(context) }
        chain.forgetUnreachableServers()
        cancelAutomatic(); resetComments(); resumeAutomatic()
    }

    func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime, client: CatalogDanmakuClient, siblings: [CatalogDanmakuEpisode] = []) async throws {
        let settings = Preferences.load(), resolver = settings.resolver(server: client.server.absoluteString)
        let active = generation
        let comments = try await client.comments(episode)
        try Task.checkCancellation()
        guard generation == active, Preferences.load() == settings else { throw CancellationError() }
        guard !comments.isEmpty else { throw TVError.unsupported(L10n.text("No danmaku found. Try another title or server.")) }
        cancelAutomatic()
        let others = siblings.isEmpty ? [] : settings.chain().resolvers
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0, superseding: others) } ?? resolver.cache.ticket()
        self.comments = comments; track = anime.title + " · " + episode.title
        let platform = episode.source.isEmpty ? anime.source : episode.source
        source = platform.isEmpty ? L10n.text("Danmaku Service") : episode.source.isEmpty ? anime.sourceTitle : episode.sourceTitle
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
        try await cacheCurrent(resolver: resolver, ticket: ticket) { context in
            guard !siblings.isEmpty else { return nil }
            if !resolver.isCustomServer {
                // Official picks follow Dandanplay, even when the episode was labelled with another platform.
                return DanmakuMapping(provider: "dandan", title: context.videoName, year: context.year,
                    tracks: siblings.map { DanmakuTrack(number: CatalogDanmakuMatcher.episodeNumber($0.title), title: $0.title, id: $0.id) })
            }
            let provider = DanmakuProvider(source: platform)
            let selectedTracks = siblings.filter { sibling in
                let siblingSource = sibling.source.isEmpty ? anime.source : sibling.source
                return provider == .automatic ? siblingSource == platform : DanmakuProvider(source: siblingSource) == provider
            }
            return DanmakuMapping(provider: provider == .automatic ? platform : provider.rawValue,
                title: context.videoName, year: context.year,
                tracks: selectedTracks.map { DanmakuTrack(number: $0.episodeNumber ?? CatalogDanmakuMatcher.episodeNumber($0.title),
                    title: $0.title, page: $0.url, id: $0.id, source: $0.source) }, animeID: anime.id, source: platform)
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
        let ticket = automaticContext.map { resolver.invalidateEpisodes(for: $0) } ?? resolver.cache.ticket()
        comments = result.comments; track = result.track; source = result.source
        fromCache = false; manuallySelected = true; selectedOverridesSource = true; currentResolver = resolver
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
        try await cacheCurrent(resolver: resolver, ticket: ticket)
    }

    func clear(keepingContext: Bool = false) {
        cancelAutomatic()
        if keepingContext, let context = automaticContext {
            // Cleared by hand: the show's next episodes no longer follow the pick either, on any server.
            let chain = Preferences.load().chain()
            chain.forget(context); chain.forgetPick(context)
            currentResolver?.forget(context); currentResolver?.forgetPick(context)
        }
        if !keepingContext { automaticContext = nil; usesSourceComments = false; allowsAutomatic = true }
        resetComments()
    }
    private func resetComments() {
        comments = []; track = ""; source = ""; fromCache = false; offset = 0; revision = UUID()
        manuallySelected = false; selectedOverridesSource = false; currentResolver = nil
    }

    func importFile(_ url: URL) async throws {
        let active = generation, ticket = MediaCache.shared.ticket()
        let worker = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= CatalogDanmakuParser.maximumBytes else { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            try Task.checkCancellation()
            let parsed = try CatalogDanmakuParser.parse(data)
            try Task.checkCancellation()
            return parsed
        }
        let parsed = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        guard generation == active else { throw CancellationError() }
        guard !parsed.isEmpty else { throw TVError.unsupported(L10n.text("No matching episode has comments.")) }
        cancelAutomatic()
        comments = parsed; track = url.deletingPathExtension().lastPathComponent
        source = L10n.text("Imported file"); fromCache = false; manuallySelected = true; selectedOverridesSource = true
        let resolver = Preferences.load().resolver(); currentResolver = resolver
        offset = 0; revision = UUID(); automaticState = "loaded"; enabled = true
        try await cacheCurrent(resolver: resolver, ticket: ticket)
    }

    /// Capture the accepted selection on the main actor; encode comments and build the show mapping off it.
    private func cacheCurrent(resolver: DanmakuResolver, ticket: MediaCache.Ticket,
                              mapping: (@Sendable (PlaybackHistoryContext) -> DanmakuMapping?)? = nil) async throws {
        guard let context = automaticContext, !comments.isEmpty else { return }
        let result = AutomaticDanmakuResult(comments: comments, track: track, source: source, state: "loaded")
        let active = generation, previous = manualWrite
        previous?.cancel()
        let write = Task.detached(priority: .utility) {
            // Two file imports can share a ticket. An older write already in SQLite must finish first.
            await previous?.value
            guard !Task.isCancelled else { return }
            resolver.cache(result, for: context, ticket: ticket)
            if !Task.isCancelled, let pick = mapping?(context), !Task.isCancelled {
                resolver.remember(pick, for: context, ticket: ticket, picked: true)
            }
        }
        manualWrite = write
        await withTaskCancellationHandler { await write.value } onCancel: { write.cancel() }
        if manualWrite == write { manualWrite = nil }
        try Task.checkCancellation()
        guard generation == active else { throw CancellationError() }
    }
}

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
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var workGeneration = UUID()
    @State private var showsImporter = false
    /// The servers in Settings, and the one searched here (#1408).
    @State private var servers = DanmakuService.servers()
    @State private var searchServer = DanmakuService.servers()[0]
    @State private var link = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    #if !os(tvOS)
                    DanmakuServiceSettings()
                    #endif
                    Section {
                        Text(status).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("danmaku.status")
                        Button(L10n.text("Retry automatic matching")) { cancelWork(); model.retryAutomatic() }.disabled(model.context == nil)
                        if !model.track.isEmpty {
                            Text(model.track).font(.subheadline)
                            Text(model.source + (model.fromCache ? " · " + L10n.text("From local cache") : "")).font(.caption).foregroundStyle(.secondary)
                            Text(L10n.text("Loaded %lld comments", model.comments.count)).foregroundStyle(.secondary)
                            #if os(tvOS)
                            Text(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                            #else
                            Stepper(value: $model.offset, in: -300...300, step: 0.5) {
                                Text(L10n.text("Time Offset: %@ s", String(format: "%+.1f", model.offset)))
                            }
                            #endif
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
                            #if os(tvOS)
                            // A form Picker pushes its own selection list on the TV, and pushing one over
                            // the player's controls closed the whole overlay mid-choice (#3647). A row that
                            // steps through the servers in place, as Settings > Danmaku does, stays put.
                            Button {
                                searchServer = servers[((servers.firstIndex(of: searchServer) ?? 0) + 1) % servers.count]
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L10n.text("Search On"))
                                    Text(DanmakuService.title(for: searchServer)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("danmaku.searchServer")
                            #else
                            Picker(L10n.text("Search On"), selection: $searchServer) {
                                ForEach(servers, id: \.self) { Text(DanmakuService.title(for: $0)).tag($0) }
                            }
                            .accessibilityIdentifier("danmaku.searchServer")
                            #endif
                        }
                        #if os(tvOS)
                        // On tvOS the row focuses as a unit, so the field never got its own focus and the
                        // pre-filled title could not be edited — only the Search button worked (#3427).
                        // Separate rows so focus can land on the field itself.
                        TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                        Button(L10n.text("Search")) { search() }.disabled(busy || keyword.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("danmaku.search")
                        #else
                        HStack {
                            TextField(L10n.text("Video title"), text: $keyword).onSubmit { search() }.accessibilityIdentifier("danmaku.keyword")
                            Button(L10n.text("Search")) { search() }.disabled(busy || keyword.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("danmaku.search")
                        }
                        #endif
                        if busy { ProgressView(L10n.text("Loading…")) }
                        if let error { Text(error).foregroundStyle(.red).font(.callout) }
                        if let anime = selectedAnime {
                            Button(L10n.text("Back to search results")) { cancelWork(); selectedAnime = nil; episodes = []; error = nil }
                            Text(anime.title).font(.headline)
                            Text(animeDetails(anime)).font(.caption).foregroundStyle(.secondary)
                            ForEach(episodes, id: \.self) { episode in
                                Button { load(episode, anime: anime) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(episode.title)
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
                      footer: { Text(L10n.text("Search sends only the title to the selected danmaku service. Choose the correct season and episode; some videos have no comments.")) }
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
                    #if !os(tvOS)
                    Section {
                        Button(L10n.text("Import Danmaku File")) { showsImporter = true }.disabled(busy)
                    } footer: { Text(L10n.text("Import Bilibili XML or Dandanplay JSON from Files. Imported comments do not require a network connection.")) }
                    #endif
                }
                // Grouped forms scroll on Mac, including a show with thousands of episodes.
                .formStyle(.grouped)
                #if os(tvOS)
                // Full screen, the screen's safe area keeps the rows in from the sides. The player's Find Danmaku tab
                // has none, so the rows ran to its edges and a focused row's plate and first letters were cut off
                // (12-03). contentMargins shifted the rows right instead of narrowing them, and hid the headers.
                .safeAreaPadding(.horizontal, 60)
                #endif
                .navigationTitle(L10n.text("Danmaku"))
                #if !os(tvOS)
                // The remote's Back closes it on Apple TV.
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
                #endif
                #if DEBUG
                .task {
                    let pick = UserDefaults.standard.integer(forKey: "qaDanmakuSearch")
                    guard pick > 0 else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    search(); await work?.value
                    guard animes.indices.contains(pick - 1) else { return }
                    select(animes[pick - 1]); await work?.value
                    try? await Task.sleep(for: .seconds(1))
                    if let last = episodes.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 500, idealHeight: 640)
        #endif
        .onAppear { keyword = CatalogDanmakuMatcher.withoutReleaseNotes(channelName.components(separatedBy: " · ").first ?? channelName) }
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
            switch result {
            case .success(let url):
                perform(onSuccess: { dismiss() }) { try await model.importFile(url) }
            case .failure(let error):
                self.error = error.localizedDescription
            }
        }
        #endif
    }

    private var status: String {
        switch model.automaticState {
        case "searching": L10n.text("Finding matching danmaku…")
        case "loaded": L10n.text("Loaded %lld comments", model.comments.count)
        case "unmatched": L10n.text("No matching episode has comments.")
        case "unavailable": L10n.text("Danmaku services are temporarily unavailable. Video playback is unaffected.")
        default: L10n.text("Automatic matching is idle.")
        }
    }
    private var source: DanmakuProvider { DanmakuProvider(rawValue: preferredSource) ?? .automatic }
    private func animeDetails(_ anime: CatalogDanmakuAnime) -> String {
        let platform = anime.source.isEmpty ? L10n.text("Unknown Source") : anime.sourceTitle
        return ([platform, anime.year ?? L10n.text("Unknown Year"), anime.type]).filter { !$0.isEmpty }.joined(separator: " · ")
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
            let results = try await CatalogDanmakuClient(address: address).search(query, source: source)
            try Task.checkCancellation(); animes = results
        }
    }
    private func select(_ anime: CatalogDanmakuAnime) {
        let address = searchServer
        perform {
            let results = try await CatalogDanmakuClient(address: address).episodes(anime)
            try Task.checkCancellation(); episodes = results; selectedAnime = anime
            if results.isEmpty { error = L10n.text("No danmaku found. Try another title or server.") }
        }
    }
    private func load(_ episode: CatalogDanmakuEpisode, anime: CatalogDanmakuAnime) {
        let address = searchServer
        perform(onSuccess: { dismiss() }) {
            try await model.load(episode, anime: anime, client: CatalogDanmakuClient(address: address), siblings: episodes)
        }
    }
    private func loadLink() {
        guard !busy else { return }
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines), server = searchServer
        guard !text.isEmpty else { return }
        perform(onSuccess: { dismiss() }) { try await model.load(page: text, server: server) }
    }
}
