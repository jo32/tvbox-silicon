import Foundation

/// One profile's library as backups read and write it: the store's own objects for the open profile (so what is restored
/// shows at once and iCloud sync hears of it), or ones opened on another profile's defaults and folder.
@MainActor public struct BackupLibrary {
    /// Where the subscription list and the profile's preferences are saved.
    public let defaults: UserDefaults
    public let favorites: Favorites
    public let playlists: MusicPlaylists
    /// The viewer's lists of titles, episodes and files to play in order (#6024).
    public let videoPlaylists: VideoPlaylists
    public let followedShows: FollowedShows
    public let followedTitles: FollowedTitles
    public let history: PlaybackHistory
    public let pinned: PinnedSources
    public let hidden: HiddenSources
    /// Sources whose titles stay out of Playback History only (#4497).
    public let hiddenHistory: HiddenHistorySources
    public let search: SearchSources
    public let hiddenLive: HiddenLiveSources
    public let order: SourceOrder
    public let watchNow: WatchNowLayout
    /// The viewer's own source groups (#3670).
    public let folders: SourceFolders
    /// The viewer's names and notes for sources (#7202).
    public let aliases: SourceAliases
    /// Category chips pinned to the front of their row, and each row's own order and hidden chips.
    public let pinnedTabs: PinnedTabs
    public let tabLayout: TabLayout

    public init(defaults: UserDefaults, favorites: Favorites, playlists: MusicPlaylists, followedShows: FollowedShows,
                followedTitles: FollowedTitles, history: PlaybackHistory, pinned: PinnedSources, hidden: HiddenSources,
                search: SearchSources, hiddenLive: HiddenLiveSources, order: SourceOrder, watchNow: WatchNowLayout,
                folders: SourceFolders, aliases: SourceAliases, pinnedTabs: PinnedTabs, tabLayout: TabLayout,
                hiddenHistory: HiddenHistorySources? = nil, videoPlaylists: VideoPlaylists? = nil) {
        self.defaults = defaults; self.favorites = favorites; self.playlists = playlists; self.followedShows = followedShows
        self.followedTitles = followedTitles; self.history = history; self.pinned = pinned; self.hidden = hidden
        self.hiddenHistory = hiddenHistory ?? HiddenHistorySources(defaults: defaults)
        self.videoPlaylists = videoPlaylists ?? VideoPlaylists(defaults: defaults)
        self.search = search
        self.hiddenLive = hiddenLive; self.order = order; self.watchNow = watchNow; self.folders = folders
        self.aliases = aliases
        self.pinnedTabs = pinnedTabs; self.tabLayout = tabLayout
    }

    /// A library that isn't open: read from, and written to, its saved state. `legacy` holds the switches that were
    /// global before they were each profile's (`WatchNowLayout`).
    /// `database`: the profile's `UserDatabase` file, where its favorites are kept; nil reads their defaults keys.
    public init(defaults: UserDefaults, playback: UserDefaults, history: PlaybackHistory, legacy: UserDefaults? = nil,
                database: URL? = nil) {
        self.init(defaults: defaults, favorites: Favorites(defaults: defaults, database: database), playlists: MusicPlaylists(defaults: defaults),
                  followedShows: FollowedShows(defaults: defaults), followedTitles: FollowedTitles(defaults: defaults), history: history,
                  pinned: PinnedSources(defaults: playback), hidden: HiddenSources(defaults: playback),
                  search: SearchSources(defaults: playback),
                  hiddenLive: HiddenLiveSources(defaults: playback), order: SourceOrder(defaults: playback),
                  watchNow: WatchNowLayout(defaults: playback, legacy: legacy),
                  folders: SourceFolders(defaults: playback), aliases: SourceAliases(defaults: playback),
                  pinnedTabs: PinnedTabs(defaults: playback), tabLayout: TabLayout(defaults: playback),
                  hiddenHistory: HiddenHistorySources(defaults: playback))
    }

    /// The subscription list saved in `defaults`.
    public static func savedSubscriptions(_ defaults: UserDefaults) -> [SubscriptionEntry] {
        defaults.data(forKey: "subscriptions").flatMap { try? JSONDecoder().decode([SubscriptionEntry].self, from: $0) } ?? []
    }

    public static func saveSubscriptions(_ entries: [SubscriptionEntry], to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(entries), forKey: "subscriptions")
    }

    public func snapshot(_ profile: Profile, subscriptions: [SubscriptionEntry]) -> ProfileBackup {
        var backup = ProfileBackup(id: profile.id, name: profile.name)
        backup.subscriptions = subscriptions
        backup.importedFiles = Self.importedTexts(subscriptions.map(\.address))
        backup.favorites = favorites.items.filter { !$0.isOwnSong }
        let own = favorites.items.compactMap { item -> MusicTrack? in if case .music(let track) = item, track.isOwn { track } else { nil } }
        if !own.isEmpty { backup.ownSongs = own; backup.favoritesOrder = favorites.items.map(\.key) }
        backup.favoriteFolders = favorites.folders
        backup.favoritePins = favorites.pins
        backup.musicCollections = favorites.musicCollections
        backup.musicArtists = favorites.musicArtists
        backup.playlists = playlists.playlists
        backup.videoPlaylists = videoPlaylists.playlists
        backup.history = history.entries
        backup.followedShows = followedShows.shows
        backup.followedTitles = followedTitles.titles
        backup.favoriteShows = followedTitles.series.shows
        backup.pinnedSources = pinned.savedKeys
        backup.hiddenSources = hidden.savedKeys
        backup.hiddenHistorySources = hiddenHistory.savedKeys
        backup.searchSourcesMode = search.mode.rawValue
        backup.searchSources = search.savedKeys
        backup.hiddenLiveSources = hiddenLive.savedKeys
        backup.sourceOrder = order.savedKeys
        backup.sourceOrderOn = order.enabled
        backup.watchNowRows = watchNow.savedKeys
        backup.watchNowHidden = watchNow.hiddenSections
        backup.sourceGroups = folders.folders
        backup.sourceAliases = aliases.aliases
        backup.pinnedTabs = pinnedTabs.savedKeys
        backup.tabOrder = tabLayout.savedOrderKeys
        backup.hiddenTabs = tabLayout.savedHiddenKeys
        backup.settings = BackupSettings.read(defaults, keys: BackupSettings.profileKeys)
        backup.settingsKeys = BackupSettings.profileKeys.keys.sorted()
        return backup
    }

    /// Restores the profile's lists; returns the subscription list to keep, which the caller saves (the store, for the open
    /// profile, also loads the new ones). Only the `parts` the backup holds are touched (Copy from iPhone or iPad can leave
    /// some out): the others stay as they are, even on Replace.
    public func restore(_ backup: ProfileBackup, subscriptions local: [SubscriptionEntry], mode: BackupMode,
                        parts: Set<BackupPart> = Set(BackupPart.allCases)) -> [SubscriptionEntry] {
        if parts.contains(.favorites) { restoreFavorites(backup, mode: mode) }
        if parts.contains(.followed) {
            followedShows.restore(BackupMerge.apply(mode, local: followedShows.shows, backup: backup.followedShows, key: \.key))
            followedTitles.restore(BackupMerge.apply(mode, local: followedTitles.titles, backup: backup.followedTitles, key: \.key))
            if let saved = backup.favoriteShows {
                let series = followedTitles.series
                series.restore(BackupMerge.apply(mode, local: series.shows, backup: saved, key: \.key))
            }
        }
        if parts.contains(.history) {
            // Continue Watching keeps the newer place of a title watched on both devices.
            history.adopt(BackupMerge.apply(mode, local: history.entries, backup: backup.history, key: \.id, changed: \.updatedAt))
            history.onChange?()
        }
        if parts.contains(.sourceSettings) { restoreSourceSettings(backup, mode: mode) }
        if parts.contains(.settings) {
            BackupSettings.write(backup.settings, to: defaults, keys: BackupSettings.profileKeys, mode: mode,
                                 covered: backup.settingsKeys.map(Set.init) ?? BackupSettings.legacyProfileKeys)
        }
        guard parts.contains(.subscriptions) else { return local }
        // A file the list names arrives before the list does, so loading it finds the file.
        ImportedFiles.adopt(backup.importedFiles)
        // A subscription in both keeps this device's name and switch: neither says which changed last.
        return BackupMerge.apply(mode, local: local, backup: backup.subscriptions, key: \.address)
    }

    private func restoreFavorites(_ backup: ProfileBackup, mode: BackupMode) {
        // Own songs come back among the others where they were; a backup without them leaves this device's.
        let saved = backup.ownSongs.map { Favorites.interleave(backup.favorites.filter { !$0.isOwnSong }, own: $0.map { .music($0) }, order: backup.favoritesOrder ?? []) }
            ?? Favorites.interleave(backup.favorites, own: favorites.items.filter(\.isOwnSong), order: favorites.items.map(\.key))
        favorites.restore(BackupMerge.apply(mode, local: favorites.items, backup: saved, key: \.key),
                          collections: BackupMerge.apply(mode, local: favorites.musicCollections, backup: backup.musicCollections, key: \.id),
                          artists: backup.musicArtists.map { BackupMerge.apply(mode, local: favorites.musicArtists, backup: $0, key: \.id) })
        favorites.restoreShelves(folders: backup.favoriteFolders, pins: backup.favoritePins, replace: mode == .replace)
        playlists.restore(BackupMerge.apply(mode, local: playlists.playlists, backup: backup.playlists, key: \.id))
        // A backup from before the lists leaves this device's as they are, even on Replace.
        if let saved = backup.videoPlaylists { videoPlaylists.restore(BackupMerge.apply(mode, local: videoPlaylists.playlists, backup: saved, key: \.id)) }
    }

    private func restoreSourceSettings(_ backup: ProfileBackup, mode: BackupMode) {
        pinned.adopt(mode == .replace ? backup.pinnedSources : BackupMerge.keys(pinned.savedKeys, backup.pinnedSources))
        pinned.onChange?()
        hidden.adopt(mode == .replace ? backup.hiddenSources : BackupMerge.keys(hidden.savedKeys, backup.hiddenSources))
        hidden.onChange?()
        // A backup from before the list leaves this device's as they are, even on Replace.
        if let kept = backup.hiddenHistorySources {
            hiddenHistory.adopt(mode == .replace ? kept : BackupMerge.keys(hiddenHistory.savedKeys, kept))
            hiddenHistory.onChange?()
        }
        // A merge keeps this device's rule once it has one: two lists of different rules don't add up.
        let backupMode = SearchSources.Mode(rawValue: backup.searchSourcesMode) ?? .except
        if mode == .replace || !search.isLimited { search.adopt(mode: backupMode, keys: backup.searchSources) }
        else if backupMode == search.mode { search.adopt(mode: backupMode, keys: BackupMerge.keys(search.savedKeys, backup.searchSources)) }
        search.onChange?()
        hiddenLive.adopt(mode == .replace ? backup.hiddenLiveSources : BackupMerge.keys(hiddenLive.savedKeys, backup.hiddenLiveSources))
        hiddenLive.onChange?()
        order.adopt(mode == .replace ? backup.sourceOrder : BackupMerge.keys(order.savedKeys, backup.sourceOrder))
        // Merge turns the custom order on when either device used it.
        let orderOn = mode == .replace ? backup.sourceOrderOn : backup.sourceOrderOn || order.enabled
        if order.enabled != orderOn { order.enabled = orderOn } else { order.onChange?() }
        // Watch Now's layout is one arrangement, not a set: a merge keeps this device's once it has one.
        if mode == .replace || watchNow.savedKeys.isEmpty { watchNow.adopt(backup.watchNowRows); watchNow.onChange?() }
        // The switches likewise: Replace takes the backup's, Merge keeps this device's. An older backup has none.
        if mode == .replace, let hidden = backup.watchNowHidden { watchNow.adoptHidden(hidden) }
        // Groups add up by id, or by name for groups made apart on two devices; Replace takes the backup's.
        if let backupGroups = backup.sourceGroups {
            let groups = mode == .replace ? backupGroups : SourceFolders.merged(folders.folders, backupGroups)
            if groups != folders.folders { folders.adopt(groups); folders.onChange?() }
        }
        // Names and notes for sources (#7202) add up, a source named on both keeping this device's; Replace takes the
        // backup's. An older backup has none and leaves this device's alone, even on Replace.
        if let backupAliases = backup.sourceAliases {
            let names = mode == .replace ? backupAliases : SourceAliases.merged(aliases.aliases, backupAliases)
            if names != aliases.aliases { aliases.adopt(names); aliases.onChange?() }
        }
        // Pinned chips, row order and hidden chips add up like the pinned sources; a row arranged on both
        // devices keeps this device's order for the chips both know, with the backup's other rows after.
        // An older backup has none of the three and leaves this device's alone, even on Replace.
        if let backupPinned = backup.pinnedTabs {
            pinnedTabs.adopt(mode == .replace ? backupPinned : BackupMerge.keys(pinnedTabs.savedKeys, backupPinned))
            pinnedTabs.onChange?()
        }
        if let backupOrder = backup.tabOrder {
            tabLayout.adoptOrder(mode == .replace ? backupOrder : BackupMerge.keys(tabLayout.savedOrderKeys, backupOrder))
        }
        if let backupHidden = backup.hiddenTabs {
            tabLayout.adoptHidden(mode == .replace ? backupHidden : BackupMerge.keys(tabLayout.savedHiddenKeys, backupHidden))
        }
        if backup.tabOrder != nil || backup.hiddenTabs != nil { tabLayout.onChange?() }
    }

    /// The text of each imported file the addresses name, by its name in the app. Unlike iCloud's, a backup has no size
    /// budget; a file that isn't text (a spider archive) stays behind.
    static func importedTexts(_ addresses: [String]) -> [String: String] {
        var texts: [String: String] = [:]
        for address in addresses where ImportedFiles.isImported(address) {
            guard let url = URL(string: address), let file = ImportedFiles.file(for: url), texts[file.lastPathComponent] == nil,
                  let data = try? Data(contentsOf: file), data.count <= 8 << 20, let text = String(data: data, encoding: .utf8) else { continue }
            texts[file.lastPathComponent] = text
        }
        return texts
    }
}

/// What a restore did, for the page to say.
public struct BackupReport: Sendable, Equatable {
    public var subscriptions = 0
    public var favorites = 0
    public var history = 0
    public var sources = 0
    public var servers = 0
    public var books = 0
    public var comics = 0
    /// Sources that didn't restore, by name: their address no longer answers, or their script no longer runs.
    public var failed: [String] = []
    /// Subscriptions and book source lists that are in this device's lists but whose address didn't answer yet, by name.
    public var waiting: [String] = []
    /// Sign-ins added from another device (Copy from iPhone or iPad); nil when none came.
    public var signIns: Int?
    public init() {}
}

/// The sources added for the whole app (music, books, comics, live plugins, subtitles) and the Cloud Files servers.
public enum BackupSources {
    /// Reads them into `document`. Off the main thread: it reads every script file. `comics`: the main profile's comic
    /// sources, which the document's own fields hold (#7700); another profile's go in its `ProfileBackup.comics`.
    public static func snapshot(into document: inout BackupDocument, comics: MangaSources = .shared) async {
        // Live plugins likewise are the main profile's (`LivePlugins.main`, #10320).
        document.servers = AListServers.load().map(BackupServer.init)
        let lx = LXSourceLibrary.shared
        document.musicSources = lx.sources.map { source in
            BackupScript(name: source.info.name, origin: source.origin, enabled: source.enabled, script: text(lx.file(source.id)))
        }
        let extensions = MusicExtensionLibrary.shared, answers = MusicExtensionAccess.shared.answers()
        document.musicExtensions = extensions.extensions.map { item in
            BackupScript(name: item.name, origin: item.origin, enabled: item.enabled, script: text(extensions.file(item.id)), access: answers[item.id])
        }
        let books = NovelSources.shared
        document.bookLists = bookLists(of: books)
        var switches: [String: Bool] = [:]
        for source in books.all {
            let on = books.isEnabled(source)
            if on == source.disabledByList { switches[source.key] = on }
        }
        document.bookSwitches = switches
        document.comicRepositories = comics.namedRepositories
        document.comicSources = comics.installed.map { source in
            BackupScript(name: source.name, key: source.key, origin: source.origin, script: try? comics.code(source.key))
        }
        document.livePluginSources = LivePlugins.main.sources.map { BackupLiveSource(url: $0.url, name: $0.name) }
        document.livePlugins = LivePlugins.main.installed.map(BackupLivePlugin.init)
        // A self-hosted server's private token sits in its path; like every other secret it stays out of the file.
        document.danmakuServers = DanmakuService.servers().filter { !DanmakuService.carriesToken($0) }
        document.danmakuServerNames = danmakuServerNames(for: document.danmakuServers)
        document.subtitleSources = await subtitleScripts(of: .shared)
    }

    /// The subtitle sources for a backup (#6073): the app's own by key with their switch (their script ships with
    /// the app), added ones with their script. Their keys are in the Keychain and never reach the file.
    static func subtitleScripts(of library: SubtitleSourceLibrary) async -> [BackupScript] {
        var scripts: [BackupScript] = []
        for item in await library.items() {
            scripts.append(BackupScript(name: item.name, key: item.id, origin: item.origin, enabled: item.enabled,
                                        script: item.builtIn ? nil : await library.keptScript(for: item.id)))
        }
        return scripts
    }

    private static func text(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file), data.count <= 8 << 20 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Adds what the backup lists and this device lacks; Replace also removes what it doesn't list. Sources are added as
    /// their pages add them, so each runs its script once to be checked; one that fails is named in the report.
    /// Only the parts the backup holds: one sent with some left out leaves those as they are here, even on Replace.
    /// `comics`: the main profile's comic sources, where the document's own go (#7700).
    /// The Cloud Files servers aren't among them: they come first (`restoreServers`), before the sign-ins they need.
    /// `copies`: what the sending device had already downloaded. Nothing waits without an end: a download gets
    /// `downloadLimit` and a script `scriptLimit`, then the restore goes on without it.
    public static func restore(_ document: BackupDocument, mode: BackupMode, report: inout BackupReport, comics: MangaSources = .shared,
                               copies: TransferCopies = TransferCopies(), progress: RestoreProgress? = nil) async {
        if document.includes(.musicSources) { await restoreMusic(document, mode: mode, report: &report, progress: progress) }
        if document.includes(.bookSources) { await restoreBooks(document, mode: mode, report: &report, copies: copies, progress: progress) }
        if document.includes(.comicSources) {
            let others = document.profiles.reduce(0) { $0 + ($1.comics?.sources.count ?? 0) }
            await restoreComics(document.mainComics, into: comics, mode: mode, report: &report, progress: progress, after: others)
        }
        if document.includes(.liveSources) {
            await restoreLivePlugins(ProfileLivePlugins(sources: document.livePluginSources, plugins: document.livePlugins), into: .main,
                                     mode: mode, report: &report, progress: progress, after: document.otherProfilesLivePlugins)
        }
        if document.includes(.danmakuServers) { restoreDanmakuServers(document, mode: mode, report: &report) }
        if document.includes(.subtitleSources) { await restoreSubtitleSources(document, mode: mode, report: &report, progress: progress) }
    }

    public static let downloadLimit: Double = 30
    static let scriptLimit: Double = 60

    public static func restoreServers(_ servers: [BackupServer], mode: BackupMode, report: inout BackupReport) {
        // A saved copy that cannot be read is not an empty list: restoring from one would
        // drop every saved server (and its password).
        guard let saved = try? AListServers.loadOrThrow() else {
            Diagnostics.shared.record(.error, "backup", "servers not read; servers not restored")
            return
        }
        func same(_ a: AListServer, _ b: AListServer) -> Bool { a.address == b.address && a.root == b.root }
        let wanted = servers.map(\.server)
        // A server already here keeps its passwords: the backup has none.
        let added = wanted.filter { server in !saved.contains { same($0, server) } }
        var next = mode == .replace ? saved.filter { server in wanted.contains { same($0, server) } } : saved
        next += added
        guard next != saved else { return }
        do {
            try AListServers.save(next)
            NotificationCenter.default.post(name: AListServers.changed, object: nil)
            report.servers += added.count
        } catch {
            Diagnostics.shared.failure("backup", "restore servers", error)
        }
    }

    static func restoreMusic(_ document: BackupDocument, mode: BackupMode, report: inout BackupReport, progress: RestoreProgress? = nil,
                             lx: LXSourceLibrary = .shared, extensions: MusicExtensionLibrary = .shared) async {
        var kept = Set<String>()
        for (index, item) in document.musicSources.enumerated() {
            await progress?.reach(.musicSources, index)
            // Already here from the same address: kept without fetching its script again, as a comic
            // source is kept by key and a book list by address. Fetching first meant a backup whose
            // copy of the script was left out (too large for the file) and whose address no longer
            // answered reported the source failed, and Replace then removed the copy already here.
            if let origin = item.origin, let existing = lx.sources.first(where: { $0.origin == origin }) {
                kept.insert(existing.id)
                // Replace takes the backup's switch for a source already here too, as it does for a
                // subtitle source; Merge leaves this device's switch as it is.
                if mode == .replace, existing.enabled != item.enabled { lx.setEnabled(existing.id, item.enabled) }
                continue
            }
            guard let script = await script(item) else { report.failed.append(item.name); continue }
            if let existing = lx.existing(script: script, origin: item.origin) {
                kept.insert(existing.id)
                if mode == .replace, existing.enabled != item.enabled { lx.setEnabled(existing.id, item.enabled) }
                continue
            }
            do {
                let source = try await AgentToolKit.withTimeout(scriptLimit) { try await lx.add(script: script, origin: item.origin) }
                if !item.enabled { lx.setEnabled(source.id, false) }
                kept.insert(source.id)
                report.sources += 1
            } catch {
                report.failed.append(item.name)
            }
        }
        if mode == .replace { for source in lx.sources where !kept.contains(source.id) { lx.remove(source.id) } }

        kept = []
        for (index, item) in document.musicExtensions.enumerated() {
            await progress?.reach(.musicSources, document.musicSources.count + index)
            if let origin = item.origin, let existing = extensions.extensions.first(where: { $0.origin == origin }) {
                kept.insert(existing.id)
                if mode == .replace, existing.enabled != item.enabled { extensions.setEnabled(existing.id, item.enabled) }
                await restoreAccess(item.access, to: existing.id, mode: mode, version: document.version)
                continue
            }
            guard let script = await script(item) else { report.failed.append(item.name); continue }
            if let existing = extensions.existing(script: script, origin: item.origin) {
                kept.insert(existing.id)
                if mode == .replace, existing.enabled != item.enabled { extensions.setEnabled(existing.id, item.enabled) }
                await restoreAccess(item.access, to: existing.id, mode: mode, version: document.version)
                continue
            }
            do {
                let added = try await AgentToolKit.withTimeout(scriptLimit) { try await extensions.add(script: script, origin: item.origin) }
                if !item.enabled { extensions.setEnabled(added.id, false) }
                kept.insert(added.id)
                await restoreAccess(item.access, to: added.id, mode: mode, version: document.version)
                report.sources += 1
            } catch {
                report.failed.append(item.name)
            }
        }
        await progress?.reach(.musicSources, document.musicSources.count + document.musicExtensions.count)
        if mode == .replace { for item in extensions.extensions where !kept.contains(item.id) { extensions.remove(item.id) } }
    }

    /// A music extension's Allow answer from a backup (#7304). Merge keeps an answer given on this device; Replace takes
    /// the backup's, Ask First included, unless the backup is from before answers were kept. Apple TV never asks, and
    /// takes none.
    static func restoreAccess(_ answer: Bool?, to id: String, mode: BackupMode, version: Int,
                              access: MusicExtensionAccess = .shared) async {
        #if !os(tvOS)
        if let answer {
            if mode == .replace || access.answers()[id] == nil { await access.set(id, to: answer ? .allowed : .denied) }
        } else if mode == .replace, version >= BackupDocument.extensionAccessVersion, access.answers()[id] != nil {
            await access.set(id, to: .asks)
        }
        #endif
    }

    /// The book source lists for a backup: each list's address and name, and the text of a list added from a file.
    static func bookLists(of books: NovelSources) -> [BackupBookList] {
        books.lists.map { list in
            BackupBookList(address: list.address, name: list.name,
                           text: ImportedFiles.isImported(list.address.absoluteString) ? text(books.file(list.address)) : nil)
        }
    }

    static func restoreBooks(_ document: BackupDocument, mode: BackupMode, report: inout BackupReport, books: NovelSources = .shared,
                             copies: TransferCopies = TransferCopies(), progress: RestoreProgress? = nil) async {
        let listed = Set(books.lists.map(\.address))
        for (index, list) in document.bookLists.enumerated() {
            await progress?.reach(.bookSources, index)
            guard !listed.contains(list.address) else { continue }
            do {
                // A list added from a file comes back from its text in the backup, and one the sending device had from its
                // copy; the others are downloaded again.
                if let text = list.text {
                    try books.add(list.address, data: Data(text.utf8), name: list.name)
                } else if let copy = copies.bookList(list.address), (try? books.add(list.address, data: copy, name: list.name)) != nil {
                } else {
                    let data: Data
                    do { data = try await AgentToolKit.withTimeout(downloadLimit) { try await NovelSources.download(list.address) } } catch {
                        // A complete list is 20 MB. It goes into the lists without its sources, as from iCloud, and
                        // `downloadMissing` gets them later.
                        books.remember(list.address, name: list.name)
                        report.waiting.append(list.name ?? NovelSources.title(of: list.address))
                        continue
                    }
                    try books.add(list.address, data: data, name: list.name)
                }
                report.sources += 1
            } catch {
                report.failed.append(list.name ?? NovelSources.title(of: list.address))
            }
        }
        await progress?.reach(.bookSources, document.bookLists.count)
        if mode == .replace {
            let wanted = Set(document.bookLists.map(\.address))
            for list in books.lists where !wanted.contains(list.address) { books.remove(list.address) }
        }
        // The viewer's switches, once the lists that hold the sources are back.
        for (on, keys) in Dictionary(grouping: document.bookSwitches, by: \.value) { books.setEnabled(on, for: keys.map(\.key)) }
    }

    /// A profile's comic sources and source lists (#7700), into that profile's `comics`. `earlier`: how many of other
    /// profiles' came before, for `progress`.
    public static func restoreComics(_ backup: ProfileComics, into comics: MangaSources, mode: BackupMode, report: inout BackupReport,
                                     progress: RestoreProgress? = nil, after earlier: Int = 0) async {
        for repository in backup.repositories { comics.addRepository(repository.address, name: repository.name) }
        let installed = Set(comics.installed.map(\.key))
        for (index, item) in backup.sources.enumerated() {
            await progress?.reach(.comicSources, earlier + index)
            guard !installed.contains(item.key ?? "") else { continue }
            guard let code = await script(item) else { report.failed.append(item.name); continue }
            do {
                _ = try await AgentToolKit.withTimeout(scriptLimit) { try await comics.install(code: code, origin: item.origin) }
                report.sources += 1
            } catch {
                report.failed.append(item.name)
            }
        }
        await progress?.reach(.comicSources, earlier + backup.sources.count)
        if mode == .replace {
            let repositories = Set(backup.repositories.map(\.address)), keys = Set(backup.sources.compactMap(\.key))
            for repository in comics.repositories where !repositories.contains(repository) { comics.removeRepository(repository) }
            for source in comics.installed where !keys.contains(source.key) { await comics.remove(source.key) }
        }
    }

    /// A profile's live plugins and their sources, into that profile's list (#10320). `earlier`: how many of other
    /// profiles' plugins were restored before these, for the progress.
    public static func restoreLivePlugins(_ backup: ProfileLivePlugins, into plugins: LivePlugins, mode: BackupMode, report: inout BackupReport,
                                          progress: RestoreProgress? = nil, after earlier: Int = 0) async {
        let sources = Set(plugins.sources.map(\.url))
        for source in backup.sources where !sources.contains(source.url) { plugins.addSource(source.url, name: source.name) }
        let missing = backup.plugins.filter { plugins.installed($0.pluginId) == nil }
        var done = earlier + backup.plugins.count - missing.count
        await progress?.reach(.liveSources, done)
        // Side by side: one after another, a few addresses that don't answer kept the page waiting for each in turn.
        await withTaskGroup(of: (name: String, installed: Bool).self) { group in
            for item in missing {
                group.addTask {
                    guard let entry = item.entry else { return (item.name, false) }
                    do {
                        try await AgentToolKit.withTimeout(downloadLimit) { try await plugins.install(entry, from: item.source) }
                        return (item.name, true)
                    } catch { return (item.name, false) }
                }
            }
            for await result in group {
                if result.installed { report.sources += 1 } else { report.failed.append(result.name) }
                done += 1
                await progress?.reach(.liveSources, done)
            }
        }
        // They came in as they finished; the platforms show in the backup's order.
        plugins.arrange(missing.map(\.pluginId))
        await progress?.reach(.liveSources, earlier + backup.plugins.count)
        if mode == .replace {
            let wantedSources = Set(backup.sources.map(\.url)), wanted = Set(backup.plugins.map(\.pluginId))
            for plugin in plugins.installed where !wanted.contains(plugin.pluginId) { plugins.uninstall(plugin.pluginId) }
            for source in plugins.sources where !wantedSources.contains(source.url) { plugins.removeSource(source.url) }
        }
    }

    /// Danmaku servers, in order. One whose path holds a private token never reaches the file, so it is entered
    /// again on the new device.
    static func restoreDanmakuServers(_ document: BackupDocument, mode: BackupMode, report: inout BackupReport) {
        let backup = document.danmakuServers.compactMap(DanmakuService.canonical)
        let local = DanmakuService.servers()
        let merged = BackupMerge.apply(mode, local: local, backup: backup, key: { $0 })
        if merged != local {
            do {
                try DanmakuService.save(servers: merged)
                report.sources += merged.filter { !local.contains($0) }.count
            } catch {
                Diagnostics.shared.failure("backup", "restore danmaku servers", error)
                return
            }
        }
        restoreDanmakuServerNames(document.danmakuServerNames, servers: backup, mode: mode)
    }

    /// The names of the servers going into a backup (#5546): only for those listed, so a server left out for its token
    /// leaves its name out too.
    static func danmakuServerNames(for servers: [String], defaults: UserDefaults = .standard) -> [String: String] {
        let listed = Set(servers.compactMap(DanmakuService.canonical))
        return DanmakuService.names(defaults: defaults).filter { listed.contains($0.key) }
    }

    /// Names from a backup for the servers it lists (#5546). Only those servers are touched: a server this device has
    /// that the backup doesn't list, such as one whose path holds a token, keeps its name. Merge keeps a name given on
    /// this device and fills an unnamed one from the backup; Replace takes the backup's names, and clears the name of a
    /// listed server the backup has no name for, since that backup was made with it cleared. A backup from before
    /// servers could be named has none at all (`nil`), and leaves this device's names as they are, even on Replace.
    static func restoreDanmakuServerNames(_ backup: [String: String]?, servers: [String], mode: BackupMode,
                                          defaults: UserDefaults = .standard) {
        guard let backup else { return }
        var given: [String: String] = [:]
        for (address, name) in backup {
            guard let key = DanmakuService.canonical(address) else { continue }
            given[key] = name
        }
        // Only the non-private servers the backup lists: a private server's token never goes into a backup, so
        // neither its name nor any other server the backup doesn't list is touched here.
        let included = Set(servers.compactMap(DanmakuService.canonical).filter { !DanmakuService.carriesToken($0) })
        let here = DanmakuService.names(defaults: defaults)
        for key in included.sorted() {
            switch mode {
            case .merge:
                guard here[key] == nil, let name = given[key] else { continue }
                DanmakuService.rename(key, to: name, defaults: defaults)
            case .replace:
                DanmakuService.rename(key, to: given[key] ?? "", defaults: defaults)
            }
        }
    }

    /// The subtitle sources (#6073). One already here keeps its keys: Merge only turns it on when the backup had
    /// it on, Replace takes the backup's switch. An older backup has none and leaves this device's as they are.
    static func restoreSubtitleSources(_ document: BackupDocument, mode: BackupMode, report: inout BackupReport,
                                       library: SubtitleSourceLibrary = .shared, progress: RestoreProgress? = nil) async {
        guard let backup = document.subtitleSources else { return }
        let existing = await library.items()
        var kept = Set<String>(), seen = Set<String>()
        for (index, item) in backup.enumerated() {
            await progress?.reach(.subtitleSources, index)
            if let key = item.key {
                guard seen.insert(key).inserted else { continue }
                if let here = existing.first(where: { $0.id == key }) {
                    kept.insert(here.id)
                    if mode == .replace { await library.setEnabled(here.id, item.enabled) }
                    else if item.enabled && !here.enabled { await library.setEnabled(here.id, true) }
                    continue
                }
            }
            guard let script = await script(item) else { report.failed.append(item.name); continue }
            do {
                let added = try await AgentToolKit.withTimeout(scriptLimit) { try await library.add(script: script, origin: item.origin) }
                if !item.enabled { await library.setEnabled(added.id, false) }
                kept.insert(added.id)
                report.sources += 1
            } catch {
                report.failed.append(item.name)
            }
        }
        await progress?.reach(.subtitleSources, backup.count)
        if mode == .replace {
            for item in await library.items() where !item.builtIn && !kept.contains(item.id) { await library.remove(item.id) }
        }
    }

    /// A script source's text: the backup's copy, else a fresh one from its address.
    private static func script(_ item: BackupScript) async -> String? {
        if let script = item.script, !script.isEmpty { return script }
        guard let origin = item.origin, ["http", "https"].contains(origin.scheme?.lowercased() ?? ""),
              let data = try? await AgentToolKit.withTimeout(downloadLimit, "The download", { try await HTTPClient().get(origin).0 }) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// The bookshelf and the comic shelf after a restore (#2165, #2983). The bookshelf is the app's, not a profile's; the
/// comic shelf is each profile's (#7714, `MangaShelfState.restore`). Their stores live in the app, which saves what
/// these return.
public enum BackupShelves {
    /// What a backup carries of the bookshelf: as iCloud sync carries it.
    public static func books(_ shelf: [NovelLibrary.ShelfBook]) -> [NovelLibrary.ShelfBook] { shelf.map(NovelLibrary.synced) }
    public static func comics(_ favorites: [MangaLibrary.Favorite]) -> [MangaLibrary.Favorite] {
        favorites.map { MangaLibrary.Favorite(comic: MangaLibrary.synced($0.comic), added: $0.added) }
    }
    public static func comics(_ history: [MangaLibrary.Progress]) -> [MangaLibrary.Progress] {
        history.map { entry in
            var entry = entry
            entry.comic = MangaLibrary.synced(entry.comic)
            return entry
        }
    }

    /// The bookshelf, most recently read first, and the books it no longer holds. Merge keeps every book; for one on both,
    /// the place read last wins. A book this device reads from the same source keeps its blurb and source variables.
    public static func books(_ local: [NovelLibrary.ShelfBook], _ backup: [NovelLibrary.ShelfBook], mode: BackupMode)
        -> (shelf: [NovelLibrary.ShelfBook], removed: [NovelLibrary.ShelfBook]) {
        let mine = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [String: NovelLibrary.ShelfBook] = mode == .merge ? mine : [:]
        for var entry in backup {
            if let kept = mine[entry.id] {
                if mode == .merge, kept.updated >= entry.updated { continue }
                if kept.book.id == entry.book.id { entry.book.intro = kept.book.intro; entry.book.variables = kept.book.variables }
            }
            next[entry.id] = entry
        }
        return (next.values.sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }, local.filter { next[$0.id] == nil })
    }

    /// Comic favorites, newest first. Merge adds the backup's; a comic on both stays as it is here.
    public static func comics(_ local: [MangaLibrary.Favorite], _ backup: [MangaLibrary.Favorite], mode: BackupMode) -> [MangaLibrary.Favorite] {
        let mine = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [String: MangaLibrary.Favorite] = mode == .merge ? mine : [:]
        // Replace makes the backup authoritative: a comic on both devices keeps the backup's
        // added time and metadata, not this device's.
        for entry in backup where next[entry.id] == nil { next[entry.id] = entry }
        return next.values.sorted { ($0.added, $1.id) > ($1.added, $0.id) }
    }

    /// Continue Reading for comics, most recent first and no longer than it may be. For a comic on both, the place read
    /// last wins.
    public static func comics(_ local: [MangaLibrary.Progress], _ backup: [MangaLibrary.Progress], mode: BackupMode) -> [MangaLibrary.Progress] {
        var next = Dictionary((mode == .merge ? local : []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in backup where next[entry.id].map({ $0.updated < entry.updated }) ?? true { next[entry.id] = entry }
        return Array(next.values.sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }.prefix(MangaLibrary.historyLimit))
    }
}
