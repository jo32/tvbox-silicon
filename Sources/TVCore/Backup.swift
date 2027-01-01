import Foundation

/// A backup of the app's setup, to move it to another device or keep it (#3020, #3057, #2918, #3049, #2914): sideloaded
/// builds have no iCloud, so this is how their people keep subscriptions and favorites. A versioned JSON document of its
/// own, apart from iCloud sync's ledgers: a file someone keeps for years must not change when sync does.
///
/// It holds each profile's library (subscriptions, favorites, Continue Watching, followed shows, source choices, a few
/// preferences) and what is added for the whole app (music, comic, book, live plugin and subtitle sources, Cloud Files servers).
/// It never holds a secret: no cookies, tokens, passwords or drive sign-ins (`encoded()` removes any that a header map
/// carried), so a backup can sit on a shared drive.
public struct BackupDocument: Codable, Sendable, Equatable {
    public static let format = "yingxia-backup"
    /// Raised when a field changes meaning or the document gains a kind of data. New fields are optional and older builds
    /// skip them; a newer document still restores what this build knows of it, and an older one restores in full.
    /// 2: each profile's own source groups (`sourceGroups`, #3670) and Watch Now's section switches (`watchNowHidden`).
    /// 3: the subtitle sources (`subtitleSources`, #6073).
    /// 4: more preferences, and the keys each settings list was read from (`settingsKeys`, #6342).
    /// 5: each music extension's Allow answer (`BackupScript.access`, #7304).
    /// 6: each other profile's own comics (`ProfileBackup.comics`, #7714, #7700); the main profile's stay where they were.
    public static let currentVersion = 6
    /// The first version whose music extensions carry their Allow answer: in an older one, none is no answer.
    public static let extensionAccessVersion = 5

    public var format = Self.format
    public var version = Self.currentVersion
    public var created: Date
    /// The device it was made on, shown in the list of backups.
    public var device: String
    public var appVersion: String
    /// The main profile first, then the others.
    public var profiles: [ProfileBackup] = []
    /// App-wide preferences, from a fixed list of keys (`BackupSettings`).
    public var settings: [String: BackupValue] = [:]
    /// The keys `settings` was read from, so Replace clears only what this backup could have held. Nil in a backup from
    /// before (#6342): its list was shorter, and a key it never had is left as this device has it.
    public var settingsKeys: [String]?
    /// Cloud Files servers: where they are and the user name, never the password.
    public var servers: [BackupServer] = []
    public var musicSources: [BackupScript] = []
    public var musicExtensions: [BackupScript] = []
    public var bookLists: [BackupBookList] = []
    /// Book sources switched against their list's default, by source key.
    public var bookSwitches: [String: Bool] = [:]
    /// The main profile's comic source lists with the names the viewer gave them (#3501); an older backup's bare
    /// addresses still read, as `MangaRepository` decodes both. Other profiles' are in their `ProfileBackup.comics`.
    public var comicRepositories: [MangaRepository] = []
    public var comicSources: [BackupScript] = []
    /// The main profile's live plugin sources and plugins (#10320); other profiles' are in `ProfileBackup.livePlugins`.
    public var livePluginSources: [BackupLiveSource] = []
    public var livePlugins: [BackupLivePlugin] = []
    /// The bookshelf with where each book was left (#2165): how a Mac, which has no iCloud, carries reading to an iPhone.
    /// Without the books' blurbs and their sources' variables, which can hold a source's session, as sync carries them.
    /// The main profile's (#7599): other profiles' are in their `ProfileBackup.bookShelf`.
    public var bookShelf: [NovelLibrary.ShelfBook] = []
    /// The main profile's comic favorites (#7714: each profile has its own; the others' are in `ProfileBackup.comics`).
    public var comicFavorites: [MangaLibrary.Favorite] = []
    /// Continue Reading for comics: where reading stopped in each.
    public var comicHistory: [MangaLibrary.Progress] = []
    /// Danmaku servers asked in order, addresses only: one with a private token in its path is left out.
    public var danmakuServers: [String] = []
    /// The names given to those servers (#5546), by address; none for a server left out of `danmakuServers`. Nil in a
    /// backup from before servers could be named, which then leaves this device's names as they are, even on Replace;
    /// an empty dictionary is a backup made with them cleared, which Replace clears here too.
    public var danmakuServerNames: [String: String]?
    /// The subtitle sources: the app's own by key with their switch, and added ones with their script, so one added
    /// from a file restores too. Their keys stay in the Keychain and are entered again. Nil in a backup from before
    /// they were kept (#6073), which then leaves this device's sources as they are, even on Replace.
    public var subtitleSources: [BackupScript]?
    /// The parts picked on the sending page of Copy from iPhone or iPad, by `BackupPart` name: a restore leaves every
    /// other part of this device as it is, even on Replace. Nil in a whole backup: every file, and every backup before
    /// parts could be picked.
    public var parts: [String]?

    public init(created: Date = Date(), device: String, appVersion: String) {
        self.created = created; self.device = device; self.appVersion = appVersion
    }

    enum CodingKeys: String, CodingKey {
        case format, version, created, device, appVersion, profiles, settings, servers, musicSources, musicExtensions, bookLists,
             bookSwitches, comicRepositories, comicSources, livePluginSources, livePlugins, bookShelf, comicFavorites, comicHistory,
             danmakuServers, danmakuServerNames, subtitleSources, settingsKeys, parts
    }

    /// Every field may be missing (an older document) and every list item may be unreadable (a newer build's): what can be
    /// read is restored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        guard format == Self.format else { throw BackupError.notABackup }
        version = c.value(.version, 1)
        created = c.value(.created, Date(timeIntervalSince1970: 0))
        device = c.value(.device, "")
        appVersion = c.value(.appVersion, "")
        profiles = c.lossy(.profiles)
        settings = c.lossyMap(.settings)
        servers = c.lossy(.servers)
        musicSources = c.lossy(.musicSources)
        musicExtensions = c.lossy(.musicExtensions)
        bookLists = c.lossy(.bookLists)
        bookSwitches = c.value(.bookSwitches, [:])
        comicRepositories = c.lossy(.comicRepositories)
        comicSources = c.lossy(.comicSources)
        livePluginSources = c.lossy(.livePluginSources)
        livePlugins = c.lossy(.livePlugins)
        bookShelf = c.lossy(.bookShelf)
        comicFavorites = c.lossy(.comicFavorites)
        comicHistory = c.lossy(.comicHistory)
        danmakuServers = c.lossy(.danmakuServers)
        danmakuServerNames = c.contains(.danmakuServerNames) ? c.lossyMap(.danmakuServerNames) : nil
        subtitleSources = c.contains(.subtitleSources) ? c.lossy(.subtitleSources) : nil
        settingsKeys = c.contains(.settingsKeys) ? c.lossy(.settingsKeys) : nil
        parts = c.contains(.parts) ? c.lossy(.parts) : nil
    }

    /// This document as a JSON value, after the pass that drops any secret a header map or a server carried.
    /// `encoded()` writes it out; posting a backup with sealed sign-ins beside it (`SignInTransfer.body`) adds
    /// its field to this value instead of decoding the finished bytes back and encoding them again.
    func scrubbedValue() throws -> JSONValue {
        BackupScrubber.scrub(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(self)))
    }

    /// The file's bytes: JSON with sorted keys, after a last pass that drops any secret a header map or a server carried.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(scrubbedValue())
    }

    /// Reads a backup file. Throws `BackupError.notABackup` for anything else (a subscription, a picture).
    /// One pass: the document's own decoding checks `format`, and its fields are read lossily, so a file that
    /// isn't a backup — or is too broken to read as one — is the same answer either way. (It used to decode a
    /// probe first and then the whole document: the file parsed twice.)
    public static func decode(_ data: Data) throws -> BackupDocument {
        do { return try JSONDecoder().decode(BackupDocument.self, from: data) }
        catch let error as BackupError { throw error }
        catch { throw BackupError.notABackup }
    }

    /// What it holds, as the restore page lists it.
    public var summary: BackupSummary {
        BackupSummary(profiles: profiles.count,
                      subscriptions: profiles.reduce(0) { $0 + $1.subscriptions.count },
                      favorites: profiles.reduce(0) { $0 + $1.favorites.count + $1.musicCollections.count + $1.playlists.count + ($1.videoPlaylists?.count ?? 0) },
                      history: profiles.reduce(0) { $0 + $1.history.count },
                      followed: count(.followed),
                      sources: musicSources.count + musicExtensions.count + bookLists.count + comicSourceCount
                        + liveSourceCount + danmakuServers.count + (subtitleSources?.count ?? 0),
                      servers: servers.count,
                      books: bookCount,
                      comics: comicCount)
    }

    /// The books on every profile's shelf (#7599).
    public var bookCount: Int { bookShelf.count + profiles.reduce(0) { $0 + ($1.bookShelf?.count ?? 0) } }
    /// The comics on every profile's shelf (#7714): the main profile's, then each other's.
    public var comicCount: Int { mainComics.comicCount + profiles.reduce(0) { $0 + ($1.comics?.comicCount ?? 0) } }
    /// Every profile's live plugins and their sources (#10320).
    public var liveSourceCount: Int {
        livePluginSources.count + livePlugins.count + profiles.reduce(0) { $0 + ($1.livePlugins?.count ?? 0) }
    }
    /// How many live plugins the profiles other than the main one hold.
    var otherProfilesLivePlugins: Int { profiles.reduce(0) { $0 + ($1.livePlugins?.plugins.count ?? 0) } }
    /// Every profile's comic sources and source lists (#7700).
    public var comicSourceCount: Int {
        mainComics.sourceCount + profiles.reduce(0) { $0 + ($1.comics?.sourceCount ?? 0) }
    }
}

public struct BackupSummary: Sendable, Equatable {
    public var profiles = 0, subscriptions = 0, favorites = 0, history = 0, followed = 0, sources = 0, servers = 0, books = 0, comics = 0
}

/// One profile's library.
public struct ProfileBackup: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var subscriptions: [SubscriptionEntry] = []
    /// Subscriptions imported from files: each file's text by its name in the app (`ImportedFiles`), as the address names it.
    public var importedFiles: [String: String] = [:]
    public var favorites: [FavoriteItem] = []
    /// Liked songs of the listener's own servers and folders, apart from `favorites` as on the device, with every liked
    /// item's key in order to put them back where they were; nil in a backup from before they were kept.
    public var ownSongs: [MusicTrack]?
    public var favoritesOrder: [String]?
    /// The Favorites page's folders and pins (#1540, #7190); nil in a backup from before them, which then leaves this
    /// device's as they are, even on Replace.
    public var favoriteFolders: [FavoriteFolder]?
    public var favoritePins: [String]?
    public var musicCollections: [MusicCollection] = []
    /// Liked artists (#5389); nil in a backup from before they were kept, which then leaves this device's as they are.
    public var musicArtists: [MusicLikedArtist]?
    public var playlists: [MusicPlaylist] = []
    /// Video playlists (#6024); nil in a backup from before them, which then leaves this device's as they are.
    public var videoPlaylists: [VideoPlaylist]?
    public var history: [PlaybackHistoryEntry] = []
    public var followedShows: [FollowedShow] = []
    public var followedTitles: [FollowedTitle] = []
    /// Series starred separately from following (#8574). Older backups leave them alone, even on Replace.
    public var favoriteShows: [FollowedShow]?
    public var pinnedSources: [String] = []
    public var hiddenSources: [String] = []
    /// Sources whose titles are kept out of Playback History only (`HiddenHistorySources`, #4497); nil in a backup from
    /// before they were kept, which then leaves this device's as they are, even on Replace.
    public var hiddenHistorySources: [String]?
    /// Global Search's own sources (`SearchSources`): the rule's raw value and its list.
    public var searchSourcesMode = SearchSources.Mode.except.rawValue
    public var searchSources: [String] = []
    public var hiddenLiveSources: [String] = []
    public var sourceOrder: [String] = []
    public var sourceOrderOn = false
    /// Watch Now's rows in their order, with the sources' rows added to it (`WatchNowLayout`).
    public var watchNowRows: [String] = []
    /// The Watch Now sections switched off (`WatchNowLayout.hiddenSections`); nil in a backup from before they were
    /// the profile's, which then leaves this device's switches as they are.
    public var watchNowHidden: [String]?
    /// The groups the viewer made on the Sources page (`SourceFolders`), with the sources moved into each; nil in a
    /// version-1 backup, which then leaves this device's groups as they are, even on Replace.
    public var sourceGroups: [SourceFolder]?
    /// The viewer's names and notes for sources (`SourceAliases`, #7202), by source; nil in a backup from before them.
    public var sourceAliases: [String: SourceAlias]?
    /// Category chips pinned to the front of their row (`PinnedTabs`), and each row's own order and hidden chips
    /// (`TabLayout`, hidden live groups among them); nil in a backup from before they were kept, which then leaves
    /// this device's as they are, even on Replace.
    public var pinnedTabs: [String]?
    public var tabOrder: [String]?
    public var hiddenTabs: [String]?
    /// The profile's own preferences, from a fixed list of keys (`BackupSettings.profileKeys`).
    public var settings: [String: BackupValue] = [:]
    /// The keys `settings` was read from; nil in a backup from before (#6342), whose list was shorter.
    public var settingsKeys: [String]?
    /// The profile's own bookshelf (#7599). Nil for the main profile, whose shelf is the document's own, and in a
    /// backup from before profiles had their own, which leaves the profile's shelf as it is.
    public var bookShelf: [NovelLibrary.ShelfBook]?
    /// The profile's own comics (#7714, #7700). Nil for the main profile, whose comics are the document's own fields where
    /// every build reads them, and in a backup from before profiles had their own (version 5 and older).
    public var comics: ProfileComics?
    /// The profile's own live plugins (#10320). Nil for the main profile and in a backup from before profiles had their
    /// own, which leaves the profile's as they are.
    public var livePlugins: ProfileLivePlugins?

    public init(id: String, name: String) { self.id = id; self.name = name }

    enum CodingKeys: String, CodingKey {
        case id, name, subscriptions, importedFiles, favorites, ownSongs, favoritesOrder, favoriteFolders, favoritePins, musicCollections, musicArtists, playlists, videoPlaylists, history, followedShows, followedTitles, favoriteShows, bookShelf,
             pinnedSources, hiddenSources, hiddenHistorySources, searchSourcesMode, searchSources, hiddenLiveSources, sourceOrder, sourceOrderOn, watchNowRows,
             watchNowHidden, sourceGroups, sourceAliases, pinnedTabs, tabOrder, hiddenTabs, settings, settingsKeys, comics, livePlugins
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, Profile.mainID)
        name = c.value(.name, "")
        subscriptions = c.lossy(.subscriptions)
        importedFiles = c.value(.importedFiles, [:])
        favorites = c.lossy(.favorites)
        ownSongs = c.contains(.ownSongs) ? c.lossy(.ownSongs) : nil
        favoritesOrder = c.contains(.favoritesOrder) ? c.lossy(.favoritesOrder) : nil
        favoriteFolders = c.contains(.favoriteFolders) ? c.lossy(.favoriteFolders) : nil
        favoritePins = c.contains(.favoritePins) ? c.lossy(.favoritePins) : nil
        musicCollections = c.lossy(.musicCollections)
        musicArtists = c.contains(.musicArtists) ? c.lossy(.musicArtists) : nil
        playlists = c.lossy(.playlists)
        videoPlaylists = c.contains(.videoPlaylists) ? c.lossy(.videoPlaylists) : nil
        history = c.lossy(.history)
        followedShows = c.lossy(.followedShows)
        followedTitles = c.lossy(.followedTitles)
        favoriteShows = c.contains(.favoriteShows) ? c.lossy(.favoriteShows) : nil
        pinnedSources = c.lossy(.pinnedSources)
        hiddenSources = c.lossy(.hiddenSources)
        hiddenHistorySources = c.contains(.hiddenHistorySources) ? c.lossy(.hiddenHistorySources) : nil
        searchSourcesMode = c.value(.searchSourcesMode, SearchSources.Mode.except.rawValue)
        searchSources = c.lossy(.searchSources)
        hiddenLiveSources = c.lossy(.hiddenLiveSources)
        sourceOrder = c.lossy(.sourceOrder)
        sourceOrderOn = c.value(.sourceOrderOn, false)
        watchNowRows = WatchNowLayout.normalized(c.lossy(.watchNowRows))
        watchNowHidden = c.contains(.watchNowHidden) ? c.lossy(.watchNowHidden) : nil
        sourceGroups = c.contains(.sourceGroups) ? c.lossy(.sourceGroups) : nil
        sourceAliases = c.contains(.sourceAliases) ? c.lossyMap(.sourceAliases) : nil
        pinnedTabs = c.contains(.pinnedTabs) ? c.lossy(.pinnedTabs) : nil
        tabOrder = c.contains(.tabOrder) ? c.lossy(.tabOrder) : nil
        hiddenTabs = c.contains(.hiddenTabs) ? c.lossy(.hiddenTabs) : nil
        settings = c.lossyMap(.settings)
        settingsKeys = c.contains(.settingsKeys) ? c.lossy(.settingsKeys) : nil
        bookShelf = c.contains(.bookShelf) ? c.lossy(.bookShelf) : nil
        comics = c.contains(.comics) ? try? c.decode(ProfileComics.self, forKey: .comics) : nil
        livePlugins = c.contains(.livePlugins) ? try? c.decode(ProfileLivePlugins.self, forKey: .livePlugins) : nil
    }
}

/// A Cloud Files server (AList, WebDAV, Emby, fnOS) without its passwords.
public struct BackupServer: Codable, Sendable, Equatable {
    public var name: String
    public var address: String
    public var root: String
    public var username: String
    public var kind: AListServer.Kind?
    /// Its other address (#2552); nil in backups from before servers had one.
    public var backupAddress: String?

    public init(_ server: AListServer) {
        name = server.name; address = BackupScrubber.withoutAccount(server.address); root = server.root
        username = server.username; kind = server.kind
        backupAddress = server.backupAddress.map(BackupScrubber.withoutAccount)
    }

    /// The server to save: its passwords are asked for again when it is opened.
    public var server: AListServer {
        var server = AListServer(name: name, address: address, root: root, username: username, kind: kind)
        server.backupAddress = backupAddress
        return server
    }
}

/// A source that is a script: an LX Music source, a music extension or a Venera comic source. The script travels with
/// it, so one imported from a file (with no address to fetch it again from) restores too.
public struct BackupScript: Codable, Sendable, Equatable {
    public var name: String
    /// A comic or subtitle source's key.
    public var key: String?
    public var origin: URL?
    public var enabled = true
    public var script: String?
    /// A music extension's Allow for the viewer's Source Variables and cookies (`MusicExtensionAccess`, #7304): nil while
    /// it asks first, and in a backup from before answers were kept (version 4 and older).
    public var access: Bool?

    public init(name: String, key: String? = nil, origin: URL?, enabled: Bool = true, script: String?, access: Bool? = nil) {
        self.name = name; self.key = key; self.origin = origin; self.enabled = enabled; self.script = script; self.access = access
    }
}

public struct BackupBookList: Codable, Sendable, Equatable {
    public var address: URL
    public var name: String?
    /// The list itself, for one added from a file: its address is the file's name in the app, which a new install
    /// cannot download, so such a list never came back from a backup (#5633).
    public var text: String?
    public init(address: URL, name: String?, text: String? = nil) { self.address = address; self.name = name; self.text = text }
}

public struct BackupLiveSource: Codable, Sendable, Equatable {
    public var url: URL
    public var name: String
    public init(url: URL, name: String) { self.url = url; self.name = name }
}

/// An installed live plugin: what its source listed, so it installs again from the same archive.
public struct BackupLivePlugin: Codable, Sendable, Equatable {
    public var pluginId: String
    public var name: String
    public var version: String
    public var summary: String
    public var zipURLs: [URL]
    public var sha256: String
    public var icon: String?
    public var requiresLogin: Bool
    public var source: URL?

    public init(_ plugin: LivePlugins.Installed) {
        pluginId = plugin.pluginId; name = plugin.name; version = plugin.version; summary = plugin.summary
        zipURLs = plugin.zipURLs; sha256 = plugin.sha256; icon = plugin.icon; requiresLogin = plugin.requiresLogin; source = plugin.source
    }

    /// The source entry to install it from again.
    public var entry: LivePlugins.Entry? {
        var json: [String: JSONValue] = ["pluginId": .string(pluginId), "version": .string(version), "platformName": .string(name),
                                         "platformDescription": .string(summary), "zipURLs": .array(zipURLs.map { .string($0.absoluteString) }),
                                         "sha256": .string(sha256), "auth": .object(["required": .bool(requiresLogin)])]
        if let icon { json["icon"] = .string(icon) }
        return LivePlugins.Entry(json: json, base: source ?? zipURLs.first ?? URL(string: "https://invalid.invalid/")!)
    }
}

/// A preference's value: the few kinds settings are saved as.
public enum BackupValue: Codable, Sendable, Equatable {
    case bool(Bool), int(Int), double(Double), string(String), strings([String]), map([String: String])

    public enum Kind: Sendable { case bool, int, double, string, strings, map }

    /// The value saved under `key`, read as `kind`; nil when nothing is saved there.
    public init?(_ defaults: UserDefaults, _ key: String, _ kind: Kind) {
        guard defaults.object(forKey: key) != nil else { return nil }
        switch kind {
        case .bool: self = .bool(defaults.bool(forKey: key))
        case .int: self = .int(defaults.integer(forKey: key))
        case .double: self = .double(defaults.double(forKey: key))
        case .string: guard let value = defaults.string(forKey: key) else { return nil }; self = .string(value)
        case .strings: guard let value = defaults.stringArray(forKey: key) else { return nil }; self = .strings(value)
        case .map: guard let value = defaults.dictionary(forKey: key) as? [String: String] else { return nil }; self = .map(value)
        }
    }

    /// Saves it under `key` when it is of the kind the key holds; a value of another kind (a damaged file) is skipped.
    public func save(_ defaults: UserDefaults, _ key: String, _ kind: Kind) {
        switch (self, kind) {
        case (.bool(let value), .bool): defaults.set(value, forKey: key)
        case (.int(let value), .int): defaults.set(value, forKey: key)
        case (.int(let value), .double): defaults.set(Double(value), forKey: key)
        case (.double(let value), .double): defaults.set(value, forKey: key)
        case (.string(let value), .string): defaults.set(value, forKey: key)
        case (.strings(let value), .strings): defaults.set(value, forKey: key)
        case (.map(let value), .map): defaults.set(value, forKey: key)
        default: break
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Int.self) { self = .int(value) }
        else if let value = try? c.decode(Double.self) { self = .double(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([String].self) { self = .strings(value) }
        else { self = .map(try c.decode([String: String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try c.encode(value)
        case .int(let value): try c.encode(value)
        case .double(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .strings(let value): try c.encode(value)
        case .map(let value): try c.encode(value)
        }
    }
}

/// Preferences go in a backup only from fixed lists of keys: a whole defaults domain also holds caches, migration marks,
/// window places and sign-in state, none of which belongs on another device.
public enum BackupSettings {
    /// Each profile's own, kept in its defaults.
    public static let profileKeys: [String: BackupValue.Kind] = [
        "autoPlayNextEpisode": .bool, "launchSection": .string, "liveGuideAddresses": .map,
        RecommendationSource.launchKey: .string,
        // Playback's next-episode precache is a profile preference too: the store restores these three from
        // defaults after a restore, so they must be carried in the backup or the old device's values survive (#3656).
        "precacheNextEpisode": .bool, "precacheNextMegabytes": .int, "precacheNextProgress": .int,
        // The prefix in minutes since #4166; the megabytes stay readable from older backups and do nothing.
        "precacheNextMinutes": .int, StreamPrecache.capKey: .int,
        "autoSwitchSourceOnFailure": .bool,
    ]
    /// The profile keys every backup before `settingsKeys` (#6342) held: Replace clears only these when such a
    /// backup lacks one. A key added since is left as this device has it.
    public static let legacyProfileKeys: Set<String> = ["autoPlayNextEpisode", "launchSection", "liveGuideAddresses"]

    public static func read(_ defaults: UserDefaults, keys: [String: BackupValue.Kind]) -> [String: BackupValue] {
        var values: [String: BackupValue] = [:]
        for (key, kind) in keys { values[key] = BackupValue(defaults, key, kind) }
        return values
    }

    /// Merge keeps what this device set and adds what it never did; Replace takes the backup's, and clears what it lacks
    /// only among the keys it `covered` (nil: all of `keys`). A backup made before a key joined the list never had it, so
    /// Replace leaves that key as this device has it instead of putting it back to its default (#6342).
    public static func write(_ values: [String: BackupValue], to defaults: UserDefaults, keys: [String: BackupValue.Kind], mode: BackupMode,
                             covered: Set<String>? = nil) {
        for (key, kind) in keys {
            if let value = values[key] {
                if mode == .replace || defaults.object(forKey: key) == nil { value.save(defaults, key, kind) }
            } else if mode == .replace, covered?.contains(key) ?? true {
                defaults.removeObject(forKey: key)
            }
        }
    }
}

public enum BackupMode: String, Sendable {
    /// Adds what the backup has to what is here; for an item in both, the one changed last.
    case merge
    /// Makes what the backup covers exactly the backup's.
    case replace
}

public enum BackupError: LocalizedError, Sendable, Equatable {
    case notABackup
    public var errorDescription: String? {
        switch self {
        case .notABackup: L10n.text("This file isn't a Yingxia backup.")
        }
    }
}

/// How Merge combines two lists of the same kind.
public enum BackupMerge {
    /// Everything in either list, once by `key`: this device's list in its order, then what only the backup has, in the
    /// backup's order. For an item in both, the one changed last wins when both say when (`changed`), else this device's.
    public static func union<T>(_ local: [T], _ backup: [T], key: (T) -> String, changed: ((T) -> Date?)? = nil) -> [T] {
        var index: [String: Int] = [:], result: [T] = []
        for item in local {
            let id = key(item)
            guard index[id] == nil else { continue }
            index[id] = result.count
            result.append(item)
        }
        for item in backup {
            let id = key(item)
            if let at = index[id] {
                if let changed, let theirs = changed(item), let ours = changed(result[at]), theirs > ours { result[at] = item }
            } else {
                index[id] = result.count
                result.append(item)
            }
        }
        return result
    }

    /// A list of keys (pinned, hidden, ordered sources): this device's, then the backup's others.
    public static func keys(_ local: [String], _ backup: [String]) -> [String] {
        union(local, backup, key: { $0 })
    }

    /// Merge or Replace for one list.
    public static func apply<T>(_ mode: BackupMode, local: [T], backup: [T], key: (T) -> String, changed: ((T) -> Date?)? = nil) -> [T] {
        mode == .replace ? union([], backup, key: key) : union(local, backup, key: key, changed: changed)
    }
}

/// The last guard against a secret in a backup: whatever a model carries, a key that names one is dropped. Header maps
/// (a live channel's, a poster's) are where cookies and tokens would ride along.
public enum BackupScrubber {
    static let secretWords = ["cookie", "authorization", "password", "passwd", "token", "secret", "credential", "apikey", "privatekey", "bearer", "session"]

    public static func isSecret(_ key: String) -> Bool {
        let joined = key.lowercased().filter { $0.isLetter || $0.isNumber }
        if secretWords.contains(where: joined.contains) { return true }
        // `X-Auth`, `X-AUTH` and `authKey` name one too (#11547), but only as a word of its own: a book's `author` stays.
        return key.split { !$0.isLetter && !$0.isNumber }.contains { part in
            part.lowercased() == "auth" || part.contains(/(^|[a-z0-9])(auth|Auth)($|[A-Z0-9])/) || part.contains(/^[A-Z]+Auth($|[A-Z0-9])/)
        }
    }

    /// Whether a request header names a secret: the words above and a few more. Those stay out of `isSecret`, because
    /// what is saved under a share link (`…?pwd=abcd`) belongs in a backup.
    static func isSecretHeader(_ name: String) -> Bool {
        let joined = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return isSecret(name) || ["passphrase", "pwd", "accesskey", "jwt"].contains(where: joined.contains)
    }

    public static func scrub(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields):
            var kept: [String: JSONValue] = [:]
            for (key, field) in fields where !isSecret(key) { kept[key] = scrub(field) }
            return .object(kept)
        case .array(let items): return .array(items.map(scrub))
        default: return value
        }
    }

    /// An address without a user name and password in it (`https://user:pass@host`).
    public static func withoutAccount(_ address: String) -> String {
        guard var parts = URLComponents(string: address), parts.user != nil || parts.password != nil else { return address }
        parts.user = nil; parts.password = nil
        return parts.string ?? address
    }
}

/// Backup files' names: `Yingxia-20261129T153000Z-iPhone.json` on a server, so the list can show when and where each was
/// made without downloading it, and `Yingxia-Backup-2026-11-29.json` for one exported by hand.
public enum BackupFileName {
    public static let prefix = "Yingxia-"
    public static let pathExtension = "json"

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }

    public static func remote(date: Date, device: String) -> String {
        let stamp = formatter("yyyyMMdd'T'HHmmss'Z'").string(from: date)
        let name = device.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-").prefix(40)
        return prefix + stamp + (name.isEmpty ? "" : "-" + name) + "." + pathExtension
    }

    /// When and on what device a server's backup was made; nil for a file that isn't one of them.
    public static func parse(_ name: String) -> (date: Date, device: String)? {
        guard name.hasPrefix(prefix), name.hasSuffix("." + pathExtension) else { return nil }
        let body = name.dropFirst(prefix.count).dropLast(pathExtension.count + 1)
        let stamp = String(body.prefix(16))
        guard stamp.count == 16, let date = formatter("yyyyMMdd'T'HHmmss'Z'").date(from: stamp) else { return nil }
        let rest = body.dropFirst(16)
        return (date, rest.hasPrefix("-") ? String(rest.dropFirst()) : "")
    }

    /// The name an exported file is offered under, in the viewer's time zone.
    public static func export(date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = formatter("yyyy-MM-dd")
        formatter.timeZone = timeZone
        return prefix + "Backup-" + formatter.string(from: date) + "." + pathExtension
    }
}

/// A plain list of subscription addresses (#3020), one per line as `name,address`, the way people share them in chats
/// and the way TXT live playlists name their channels. Reading one is forgiving: a bare address, a `name address` or
/// `name：address` line, and `#` comments all work.
public enum SubscriptionList {
    public struct Item: Sendable, Equatable {
        public var name: String
        public var address: String
        public init(name: String, address: String) { self.name = name; self.address = address }
    }

    public static func text(_ items: [Item]) -> String {
        items.map { item in
            let name = item.name.replacingOccurrences(of: ",", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? item.address : name + "," + item.address
        }.joined(separator: "\n") + (items.isEmpty ? "" : "\n")
    }

    public static func parse(_ text: String) -> [Item] {
        var seen = Set<String>(), items: [Item] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { continue }
            let item: Item
            if let start = line.range(of: "[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
                let address = line[start.lowerBound...].split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                let name = line[..<start.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: ",，|:：=").union(.whitespaces))
                item = Item(name: name, address: address)
            } else if !line.contains(where: \.isWhitespace), line.contains(".") {
                // A bare host and path, as people type them.
                item = Item(name: "", address: line)
            } else { continue }
            guard !item.address.isEmpty, seen.insert(item.address).inserted else { continue }
            items.append(item)
        }
        return items
    }
}

/// Lists inside a backup are read item by item: one a newer build wrote in a shape this build can't read is skipped,
/// not the whole list.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    func lossy<T: Decodable>(_ key: Key) -> [T] {
        ((try? decodeIfPresent([Lossy<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
    }

    func lossyMap<T: Decodable>(_ key: Key) -> [String: T] {
        ((try? decodeIfPresent([String: Lossy<T>].self, forKey: key)) ?? nil)?.compactMapValues(\.value) ?? [:]
    }

    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}
