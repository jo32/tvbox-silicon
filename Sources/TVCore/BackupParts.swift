import Foundation

/// A part of a backup that Copy from iPhone or iPad lets the viewer leave out on the sending page. A backup that leaves
/// parts out names the ones it has (`BackupDocument.parts`), and a restore leaves every other part of the receiving
/// device as it is, even on Replace.
public enum BackupPart: String, CaseIterable, Sendable, Hashable {
    /// The profiles other than the main one: without them only the main profile's library goes.
    case profiles
    case subscriptions, favorites, history, followed
    /// Each profile's source choices: pinned, hidden and ordered sources, Global Search's sources, groups, names,
    /// Watch Now's layout and the category chips.
    case sourceSettings
    /// The app's and each profile's preferences.
    case settings
    case books, comics
    case musicSources, bookSources, comicSources, liveSources, subtitleSources, danmakuServers, servers
}

extension BackupDocument {
    /// Whether the backup holds `part`: a whole backup holds every part.
    public func includes(_ part: BackupPart) -> Bool { parts.map { $0.contains(part.rawValue) } ?? true }

    /// The parts it holds.
    public var includedParts: Set<BackupPart> { Set(BackupPart.allCases.filter(includes)) }

    /// How many things of `part` it holds, as the sending page lists them.
    public func count(_ part: BackupPart) -> Int {
        switch part {
        case .profiles: profiles.count
        case .subscriptions: profiles.reduce(0) { $0 + $1.subscriptions.count }
        case .favorites: profiles.reduce(0) { $0 + $1.favorites.count + $1.musicCollections.count + $1.playlists.count + ($1.videoPlaylists?.count ?? 0) }
        case .history: profiles.reduce(0) { $0 + $1.history.count }
        case .followed: profiles.reduce(0) { $0 + $1.followedShows.count + $1.followedTitles.count + ($1.favoriteShows?.count ?? 0) }
        case .sourceSettings: profiles.reduce(0) { $0 + $1.sourceSettingsCount }
        case .settings: settings.count + profiles.reduce(0) { $0 + $1.settings.count }
        case .books: bookCount
        case .comics: comicCount
        case .musicSources: musicSources.count + musicExtensions.count
        case .bookSources: bookLists.count
        case .comicSources: comicSourceCount
        case .liveSources: liveSourceCount
        case .subtitleSources: subtitleSources?.count ?? 0
        case .danmakuServers: danmakuServers.count
        case .servers: servers.count
        }
    }

    /// The backup with only the `picked` parts, naming them in `parts` so the other device leaves the rest alone.
    /// Every part picked gives the whole backup, as it was before parts could be picked.
    public func only(_ picked: Set<BackupPart>) -> BackupDocument {
        guard picked != Set(BackupPart.allCases) else { return self }
        var copy = self
        copy.parts = BackupPart.allCases.filter(picked.contains).map(\.rawValue)
        // The main profile comes first; without Profiles only its library goes.
        if !picked.contains(.profiles) { copy.profiles = Array(profiles.prefix(1)) }
        copy.profiles = copy.profiles.map { $0.only(picked) }
        if !picked.contains(.settings) { copy.settings = [:]; copy.settingsKeys = [] }
        if !picked.contains(.books) { copy.bookShelf = [] }
        if !picked.contains(.comics) { copy.comicFavorites = []; copy.comicHistory = [] }
        if !picked.contains(.musicSources) { copy.musicSources = []; copy.musicExtensions = [] }
        if !picked.contains(.bookSources) { copy.bookLists = []; copy.bookSwitches = [:] }
        if !picked.contains(.comicSources) { copy.comicRepositories = []; copy.comicSources = [] }
        if !picked.contains(.liveSources) { copy.livePluginSources = []; copy.livePlugins = [] }
        if !picked.contains(.subtitleSources) { copy.subtitleSources = nil }
        if !picked.contains(.danmakuServers) { copy.danmakuServers = []; copy.danmakuServerNames = nil }
        if !picked.contains(.servers) { copy.servers = [] }
        return copy
    }
}

extension ProfileBackup {
    /// The profile's source choices, counted for the sending page.
    var sourceSettingsCount: Int {
        pinnedSources.count + hiddenSources.count + (hiddenHistorySources?.count ?? 0) + hiddenLiveSources.count + searchSources.count + sourceOrder.count
            + (sourceGroups?.count ?? 0) + (sourceAliases?.count ?? 0) + (pinnedTabs?.count ?? 0) + (hiddenTabs?.count ?? 0)
            + (watchNowHidden?.count ?? 0)
    }

    /// The profile with only the `picked` parts; the rest is left at its empty start, which a restore doesn't read.
    func only(_ picked: Set<BackupPart>) -> ProfileBackup {
        var copy = ProfileBackup(id: id, name: name)
        if picked.contains(.subscriptions) { copy.subscriptions = subscriptions; copy.importedFiles = importedFiles }
        if picked.contains(.favorites) {
            copy.favorites = favorites; copy.ownSongs = ownSongs; copy.favoritesOrder = favoritesOrder
            copy.favoriteFolders = favoriteFolders; copy.favoritePins = favoritePins
            copy.musicCollections = musicCollections; copy.musicArtists = musicArtists; copy.playlists = playlists
            copy.videoPlaylists = videoPlaylists
        }
        if picked.contains(.history) { copy.history = history }
        if picked.contains(.followed) {
            copy.followedShows = followedShows; copy.followedTitles = followedTitles; copy.favoriteShows = favoriteShows
        }
        if picked.contains(.sourceSettings) {
            copy.pinnedSources = pinnedSources; copy.hiddenSources = hiddenSources
            copy.hiddenHistorySources = hiddenHistorySources
            copy.searchSourcesMode = searchSourcesMode; copy.searchSources = searchSources
            copy.hiddenLiveSources = hiddenLiveSources; copy.sourceOrder = sourceOrder; copy.sourceOrderOn = sourceOrderOn
            copy.watchNowRows = watchNowRows; copy.watchNowHidden = watchNowHidden
            copy.sourceGroups = sourceGroups; copy.sourceAliases = sourceAliases
            copy.pinnedTabs = pinnedTabs; copy.tabOrder = tabOrder; copy.hiddenTabs = hiddenTabs
        }
        // An older build that took this would clear only the keys named, so an empty list clears none.
        if picked.contains(.settings) { copy.settings = settings; copy.settingsKeys = settingsKeys } else { copy.settingsKeys = [] }
        // The profile's own bookshelf (#7599) goes with the Books part.
        if picked.contains(.books) { copy.bookShelf = bookShelf }
        // The profile's own comics (#7714, #7700) go with the Comics and Comic Sources parts, as the main profile's do.
        copy.comics = comics?.only(picked)
        if picked.contains(.liveSources) { copy.livePlugins = livePlugins }
        return copy
    }
}
