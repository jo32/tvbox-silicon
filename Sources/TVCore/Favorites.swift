import Foundation
import Observation

public enum FavoriteKind: String, Codable, Sendable, CaseIterable {
    case live, video, episode, music, cloud
}

public struct FavoriteVideo: Codable, Hashable, Sendable {
    public var origin: URL
    public var sourceKey: String
    public var sourceName: String
    public var videoID: String
    public var videoName: String
    public var poster: URL?
    public var posterHeaders: [String: String]
    public var year: String?

    public init(origin: URL, sourceKey: String, sourceName: String, videoID: String, videoName: String, poster: URL?, posterHeaders: [String: String], year: String?) {
        self.origin = origin
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.videoID = videoID
        self.videoName = videoName
        self.poster = poster.flatMap(PosterResource.storable)
        self.posterHeaders = posterHeaders
        self.year = year
    }

    public init(origin fallback: URL, site: Site, video: Video) {
        self.init(origin: site.origin(or: fallback), sourceKey: site.sourceKey, sourceName: site.name, videoID: video.id, videoName: video.name, poster: video.poster, posterHeaders: video.posterHeaders, year: video.year)
    }

    /// Enough for the detail page to refetch this title. Playback addresses are not stored.
    public func listingVideo() -> Video? {
        var json: [String: JSONValue] = ["vod_id": .string(videoID), "vod_name": .string(videoName)]
        if let year { json["vod_year"] = .string(year) }
        if let poster { json["vod_pic"] = .string(posterField(poster)) }
        return Video(json: json, origin: origin)
    }

    /// `Video` reads artwork headers from the TVBox suffix on `vod_pic`.
    private func posterField(_ poster: URL) -> String {
        let headers = posterHeaders.filter { name, value in
            name.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil && !value.contains("\r") && !value.contains("\n")
        }
        guard !headers.isEmpty else { return poster.absoluteString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(headers), let json = String(data: data, encoding: .utf8) else { return poster.absoluteString }
        return poster.absoluteString + "@Headers=" + json
    }
}

public struct FavoriteEpisode: Codable, Hashable, Sendable {
    public var video: FavoriteVideo
    public var episodeFlag: String
    public var episodeName: String
    public var episodeID: String

    public init(video: FavoriteVideo, episodeFlag: String, episodeName: String, episodeID: String) {
        self.video = video
        self.episodeFlag = episodeFlag
        self.episodeName = episodeName
        self.episodeID = episodeID
    }

    public func historyContext() -> PlaybackHistoryContext {
        var context = PlaybackHistoryContext(origin: video.origin, sourceKey: video.sourceKey, sourceName: video.sourceName, videoID: video.videoID, videoName: video.videoName, poster: video.poster, episodeID: episodeID, episodeName: episodeName, episodeFlag: episodeFlag)
        context.year = video.year
        context.posterHeaders = video.posterHeaders.isEmpty ? nil : video.posterHeaders
        return context
    }

    /// Continue Watching's position only when that entry is still this episode. A later episode of the same video starts at 0. A finished entry also starts at 0, matching `resumePosition`.
    public func resumePosition(in entries: [PlaybackHistoryEntry]) -> Double {
        guard let entry = entries.first(where: { item in
            item.context.origin == video.origin && item.context.sourceKey == video.sourceKey && item.context.videoID == video.videoID
                && item.context.episodeFlag == episodeFlag && item.context.episodeName == episodeName
        }) else { return 0 }
        return entry.resumePosition
    }
}

public struct FavoriteCloudFile: Codable, Hashable, Sendable {
    public var driveKey: String
    public var folderID: String
    public var folderName: String
    public var fileID: String
    public var fileName: String
    public var size: Int64
    /// Missing in older favorites and playback history: those entries are files.
    public var isFolder: Bool?

    public init(driveKey: String, folderID: String, folderName: String, fileID: String, fileName: String, size: Int64, isFolder: Bool? = nil) {
        self.driveKey = driveKey
        self.folderID = folderID
        self.folderName = folderName
        self.fileID = fileID
        self.fileName = fileName
        self.size = size
        self.isFolder = isFolder
    }

    public var cloudFile: CloudFile {
        CloudFile(id: fileID, name: fileName, isFolder: isFolder == true, size: size)
    }
}

public enum FavoriteItem: Codable, Hashable, Sendable, Identifiable {
    case live(Channel)
    case video(FavoriteVideo)
    case episode(FavoriteEpisode)
    case music(MusicTrack)
    case cloud(FavoriteCloudFile)

    public var kind: FavoriteKind {
        switch self {
        case .live: .live
        case .video: .video
        case .episode: .episode
        case .music: .music
        case .cloud: .cloud
        }
    }

    public var key: String {
        switch self {
        case .live(let channel):
            if LiveCatalog.isRoomAddress(channel.url) { return "live|" + channel.url.absoluteString }
            return "live|" + channel.id
        case .video(let video):
            return "video|" + EpisodeSkipSettings.scope(origin: video.origin, source: video.sourceKey, video: video.videoID)
        case .episode(let episode):
            let videoKey = EpisodeSkipSettings.scope(origin: episode.video.origin, source: episode.video.sourceKey, video: episode.video.videoID)
            return "episode|" + videoKey + "|" + episode.episodeFlag + "|" + episode.episodeName
        case .music(let track):
            return "music|" + track.id
        case .cloud(let file):
            return "cloud|" + file.driveKey + "|" + file.fileID
        }
    }

    public var id: String { key }

    public func matches(_ other: FavoriteItem) -> Bool {
        switch (self, other) {
        case (.live(let saved), .live(let channel)):
            return saved.id == channel.id || (LiveCatalog.isRoomAddress(channel.url) && saved.url == channel.url)
        default:
            return key == other.key
        }
    }
}

struct FavoriteDocument: Codable {
    var version: Int
    var items: [FavoriteItem]
}

/// Liked songs of the listener's own servers and folders, saved apart from `FavoriteDocument` (#4817, #4860), with
/// every liked item's key in the list's order, so they come back between the others where they were.
struct FavoriteOwnDocument: Codable {
    var tracks: [MusicTrack]
    var order: [String]
}

extension FavoriteItem {
    /// A song of the listener's own server or folder: its platform is one an older build cannot read.
    public var isOwnSong: Bool {
        if case .music(let track) = self { return track.isOwn }
        return false
    }
}

@MainActor @Observable public final class Favorites {
    public private(set) var items: [FavoriteItem] = [] { didSet { revision &+= 1; rebuildLookup() } }
    /// The same items for `contains`, which runs for every card a list renders: the keys of the
    /// non-live items, and live channels by id and by address (a room counts by its address, as
    /// `FavoriteItem.matches`). Rebuilt whenever `items` changes, as `HiddenSources.lookup` is.
    private var lookupKeys: Set<String> = []
    private var liveIDs: Set<String> = []
    private var liveURLs: Set<URL> = []
    /// Bumps whenever `items` changes, so a list worked out from them can be kept until then (`Store.visibleFavorites`).
    public private(set) var revision = 0
    public private(set) var persistenceError: String?
    private let defaults: UserDefaults
    /// Encoding and saving the whole lists, off the main actor, one snapshot at a time and in the
    /// order they were taken. Shared, so favorites made again (another profile) read what the last
    /// instance queued: `init` waits for it first.
    private static let writer = DispatchQueue(label: "favorites.writer", qos: .utility)
    /// Which `persist` was queued last, so an older write finishing late never reports its error
    /// over a newer one's success.
    @ObservationIgnored private var persistGeneration = 0
    private static let storageKey = "favorites"
    /// Albums and playlists liked from their pages, newest first (#720). Kept apart from `items`: a new `FavoriteItem`
    /// case would make an older build, or another device on one, fail to read the whole list.
    public private(set) var musicCollections: [MusicCollection] = []
    private static let collectionsKey = "favoriteMusicCollections"
    /// The order the viewer gave Liked Albums & Playlists by moving some to the top (#6938), by id. Kept apart from
    /// `musicCollections`, whose order is when each was liked: iCloud merges that list newest first.
    private var collectionOrder: [String] = []
    private static let collectionOrderKey = "favoriteMusicCollectionsOrder"
    /// The favorites pinned to the top of the Favorites page (#7190), by key, the latest pinned first. Kept apart from
    /// `items`, whose saved and synced shape older builds read whole: a new field there would cost them the list.
    public internal(set) var pins: [String] = []
    static let pinsKey = "favoritePins"
    /// The viewer's own folders of favorites (#1540, #1884), kept apart from `items` for the same reason.
    public internal(set) var folders: [FavoriteFolder] = []
    static let foldersKey = "favoriteFolders"
    /// What kind of title each favorite is, by its `watchScope` (`FavoriteType`), kept apart from `items` for the same
    /// reason. Learned on this device as titles open, so not synced.
    public internal(set) var types: [String: FavoriteType] = [:]
    static let typesKey = "favoriteTypes"
    /// The folder Watch Now's Favorites row shows (#8396), by id; nil shows every favorite.
    public internal(set) var homeFolderID: String?
    static let homeFolderKey = "favoriteHomeFolder"
    /// Called after the viewer pins or unpins a favorite, and after a folder changes, for their own iCloud keys.
    @ObservationIgnored public var onPinsChange: (@MainActor () -> Void)?
    @ObservationIgnored public var onFoldersChange: (@MainActor () -> Void)?
    /// Artists liked from their pages, newest first (#5389). Kept apart from `items` for the same reason as the albums.
    public private(set) var musicArtists: [MusicLikedArtist] = []
    private static let artistsKey = "favoriteMusicArtists"
    /// Fuller copies of liked songs, by song ID: the cover and other catalogs' IDs found when one played (#3865). A song
    /// liked from a list that gave it no cover kept none, and only its one catalog's channels, for good. Kept on this
    /// device beside the list and not synced: a changed item takes a new sync stamp, and other devices then move it to
    /// the top of Liked Songs.
    private var widened: [String: MusicTrack] = [:]
    private static let widenedKey = "favoriteMusicWidened"
    /// Liked songs of the listener's own servers and folders (#4817, #4860) are in `items` like any song, but saved and
    /// synced apart from the rest: an older build, or another device on one, that met their platforms in the
    /// favorites list would fail to read all of it, and stop syncing it.
    private static let ownKey = "favoriteOwnSongs"
    /// Called after the viewer changes the list (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    /// Called after the listener likes or unlikes an album or playlist (#4851), and an artist (#5389), for iCloud sync.
    @ObservationIgnored public var onCollectionsChange: (@MainActor () -> Void)?
    @ObservationIgnored public var onArtistsChange: (@MainActor () -> Void)?
    /// Called after liked songs of the listener's own servers and folders change, for their own iCloud key.
    @ObservationIgnored public var onOwnSongsChange: (@MainActor () -> Void)?
    /// How the favorites, own songs, fuller copies, liked albums and artists are saved: as JSON, or (Apple TV)
    /// compressed: see `Storage`. Only while there is no `database`: with one, the lists are its rows and the
    /// defaults keys are the copy an older build left, untouched for a release (`UserDatabase`).
    private let compresses: Bool
    /// The profile's `UserDatabase` file, when the caller gave one; nil keeps the defaults keys (tests, QA).
    private let databaseURL: URL?
    /// Where the lists are kept, one row per item (`DownloadIndex.List`, table `items`), and the small values
    /// (`favorite_values`); nil when the file can't be opened or read, and then the defaults keys are read and
    /// saved as before. The own songs are rows of the one list, in their places: apart only in what iCloud sync
    /// and backups carry, as before.
    @ObservationIgnored private var database: Database?
    private let itemRows = DownloadIndex.List<FavoriteItem>("favorites", id: \.key)
    private let collectionRows = DownloadIndex.List<MusicCollection>("favoriteCollections", id: \.id)
    private let collectionOrderRows = DownloadIndex.List<String>("favoriteCollectionOrder", id: { $0 })
    private let artistRows = DownloadIndex.List<MusicLikedArtist>("favoriteArtists", id: \.id)
    private let widenedRows = DownloadIndex.List<MusicTrack>("favoriteWidened", id: \.id)
    private let pinRows = DownloadIndex.List<String>("favoritePins", id: { $0 })
    private let folderRows = DownloadIndex.List<FavoriteFolder>("favoriteFolders", id: \.id)
    /// Every store copied into the file once (`UserDatabase.importOnce`).
    private static let storeNames = ["favorites", "favoriteCollections", "favoriteCollectionOrder", "favoriteArtists",
                                     "favoriteWidened", "favoritePins", "favoriteFolders", "favoriteTypes", "favoriteHomeFolder"]

    /// Whether saves go to the database rather than the defaults keys.
    public var usesDatabase: Bool { database != nil }

    #if os(tvOS)
    nonisolated public static let compressesByDefault = true
    #else
    nonisolated public static let compressesByDefault = false
    #endif

    /// `database`: the profile's `UserDatabase` file to keep the lists in; nil, or a file that can't be opened
    /// or read, keeps them in `defaults` as before. The defaults keys are copied in once, in the transaction
    /// that first reads the file, and left as they are.
    public init(defaults: UserDefaults = .standard, compresses: Bool = Favorites.compressesByDefault, database: URL? = nil) {
        // Writes the last instance queued land before this one reads the defaults (or copies them in).
        Self.writer.sync {}
        self.defaults = defaults
        self.compresses = compresses
        databaseURL = database
        if let database, let opened = UserDatabase.open(database) {
            do {
                let loaded = try opened.write { db in try load(db, aside: database.deletingLastPathComponent()) }
                items = loaded.items
                musicCollections = loaded.collections
                collectionOrder = loaded.collectionOrder
                musicArtists = loaded.artists
                widened = loaded.widened
                pins = loaded.pins
                folders = loaded.folders
                types = loaded.types
                homeFolderID = loaded.homeFolderID
                self.database = opened
                // `didSet` does not run for the assignments above, and `adoptVideoFavorites` asks `contains`.
                rebuildLookup()
                if adoptVideoFavorites() { persist() }
                return
            } catch {
                Diagnostics.shared.record(.error, "database", "favorites read failed, using their defaults keys: \(error)")
            }
        }
        if let data = Storage.data(defaults, Self.collectionsKey), let saved = try? JSONDecoder().decode([MusicCollection].self, from: data) {
            musicCollections = saved
        }
        if let data = Storage.data(defaults, Self.collectionOrderKey),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            collectionOrder = saved
        } else {
            collectionOrder = defaults.stringArray(forKey: Self.collectionOrderKey) ?? []
        }
        if let data = Storage.data(defaults, Self.artistsKey), let saved = try? JSONDecoder().decode([MusicLikedArtist].self, from: data) {
            musicArtists = saved
        }
        if let data = Storage.data(defaults, Self.widenedKey), let saved = try? JSONDecoder().decode([String: MusicTrack].self, from: data) {
            widened = saved
        }
        pins = defaults.stringArray(forKey: Self.pinsKey) ?? []
        if let data = Storage.data(defaults, Self.foldersKey), let saved = try? JSONDecoder().decode([FavoriteFolder].self, from: data) {
            folders = saved
        }
        types = (defaults.dictionary(forKey: Self.typesKey) as? [String: String] ?? [:]).compactMapValues(FavoriteType.init(rawValue:))
        homeFolderID = defaults.string(forKey: Self.homeFolderKey)
        // An Apple TV build before `Storage` saved JSON: it moves to the compressed keys once, on this first save.
        var migrated = compresses && Storage.hasJSON(defaults, [Self.storageKey, Self.ownKey, Self.widenedKey,
                                                                Self.collectionsKey, Self.collectionOrderKey, Self.artistsKey])
        if let data = Storage.data(defaults, Self.storageKey) {
            if let document = try? JSONDecoder().decode(FavoriteDocument.self, from: data), document.version == 2 {
                items = document.items
            } else if let channels = try? JSONDecoder().decode([Channel].self, from: data) {
                items = channels.map { .live($0) }
                migrated = true
            }
        }
        // Own songs saved in the favorites list itself (by a build before they were kept apart) move out of it.
        if items.contains(where: \.isOwnSong) { migrated = true }
        if let data = Storage.data(defaults, Self.ownKey), let own = try? JSONDecoder().decode(FavoriteOwnDocument.self, from: data) {
            items = Self.interleave(items.filter { !$0.isOwnSong }, own: own.tracks.map { .music($0) }, order: own.order)
        }
        if adoptVideoFavorites() { migrated = true }
        if migrated {
            persist()
            if compresses { persistWidened(); persistCollections(); persistCollectionOrder(); persistArtists() }
        }
        // `didSet` does not run for the assignments above.
        rebuildLookup()
    }

    private func rebuildLookup() {
        lookupKeys = []
        liveIDs = []
        liveURLs = []
        for item in items {
            if case .live(let channel) = item {
                liveIDs.insert(channel.id)
                liveURLs.insert(channel.url)
            } else {
                lookupKeys.insert(item.key)
            }
        }
    }

    private struct Loaded {
        var items: [FavoriteItem]
        var collections: [MusicCollection]
        var collectionOrder: [String]
        var artists: [MusicLikedArtist]
        var widened: [String: MusicTrack]
        var pins: [String]
        var folders: [FavoriteFolder]
        var types: [String: FavoriteType]
        var homeFolderID: String?
    }

    /// Every list as saved in the database, after copying the defaults keys the first time, in the caller's
    /// transaction: a key that is there but can't be read throws, so nothing is copied or noted and the caller
    /// falls back to the keys themselves, as a build that never moved would read them.
    private func load(_ db: Database.Connection, aside: URL) throws -> Loaded {
        let defaults = self.defaults
        let items = try itemRows.load(db, importing: { try Self.legacyItems(defaults) }, aside: aside)
        let collections = try collectionRows.load(db, importing: { try Self.legacy([MusicCollection].self, defaults, Self.collectionsKey) ?? [] }, aside: aside)
        let order = try collectionOrderRows.load(db, importing: { try Self.legacyCollectionOrder(defaults) }, aside: aside)
        let artists = try artistRows.load(db, importing: { try Self.legacy([MusicLikedArtist].self, defaults, Self.artistsKey) ?? [] }, aside: aside)
        let widened = try widenedRows.load(db, importing: {
            try (Self.legacy([String: MusicTrack].self, defaults, Self.widenedKey) ?? [:]).values.sorted { $0.id < $1.id }
        }, aside: aside)
        let pins = try pinRows.load(db, importing: { defaults.stringArray(forKey: Self.pinsKey) ?? [] }, aside: aside)
        let folders = try folderRows.load(db, importing: { try Self.legacy([FavoriteFolder].self, defaults, Self.foldersKey) ?? [] }, aside: aside)
        let types = try Self.loadValue("favoriteTypes", db, importing: {
            (defaults.dictionary(forKey: Self.typesKey) as? [String: String] ?? [:]).compactMapValues(FavoriteType.init(rawValue:))
        }) ?? [:]
        let home = try Self.loadValue("favoriteHomeFolder", db, importing: { defaults.string(forKey: Self.homeFolderKey) })
        return Loaded(items: items, collections: collections, collectionOrder: order, artists: artists,
                      widened: Dictionary(widened.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                      pins: pins, folders: folders, types: types, homeFolderID: home)
    }

    /// One small value of `favorite_values`, after copying what the defaults held the first time.
    private static func loadValue<Value: Codable>(_ name: String, _ db: Database.Connection,
                                                  importing legacy: () -> Value?) throws -> Value? {
        try UserDatabase.importOnce(name, db) {
            if let value = legacy() {
                try db.execute("INSERT OR REPLACE INTO favorite_values(key, value) VALUES (?, ?)",
                               [.text(name), .blob(try JSONEncoder().encode(value))])
            }
        }
        return try db.query("SELECT value FROM favorite_values WHERE key = ?", [.text(name)]) { row in
            row.data(0).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
        }.first ?? nil
    }

    /// What a defaults key kept, or nil when it kept nothing. A key that is there but can't be read throws:
    /// it is not an empty list, and copying it as one would lose it for good once the copy is noted.
    private static func legacy<Value: Decodable>(_ type: Value.Type, _ defaults: UserDefaults, _ key: String) throws -> Value? {
        guard let data = Storage.data(defaults, key) else { return nil }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    private static func legacyCollectionOrder(_ defaults: UserDefaults) throws -> [String] {
        if let saved = try legacy([String].self, defaults, collectionOrderKey) { return saved }
        return defaults.stringArray(forKey: collectionOrderKey) ?? []
    }

    /// The favorites as the defaults keys kept them: the document (or the channels of the build before it),
    /// with the own songs put back between the others where their order had them.
    private static func legacyItems(_ defaults: UserDefaults) throws -> [FavoriteItem] {
        var items: [FavoriteItem] = []
        if let data = Storage.data(defaults, storageKey) {
            if let document = try? JSONDecoder().decode(FavoriteDocument.self, from: data), document.version == 2 {
                items = document.items
            } else if let channels = try? JSONDecoder().decode([Channel].self, from: data) {
                items = channels.map { .live($0) }
            } else {
                // A document this build can't read whole (a newer one's, say): not an empty list.
                throw CocoaError(.coderReadCorrupt)
            }
        }
        if let own = try legacy(FavoriteOwnDocument.self, defaults, ownKey) {
            items = interleave(items.filter { !$0.isOwnSong }, own: own.tracks.map { .music($0) }, order: own.order)
        }
        return items
    }

    /// `base` with the own songs put back where `order` had them; own songs it did not have go to the top.
    static func interleave(_ base: [FavoriteItem], own: [FavoriteItem], order: [String]) -> [FavoriteItem] {
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        var result = own.filter { rank[$0.key] == nil }
        let placed = own.compactMap { item in rank[item.key].map { (item, $0) } }.sorted { $0.1 < $1.1 }
        var next = placed.startIndex
        for item in base {
            if let at = rank[item.key] {
                while next < placed.endIndex, placed[next].1 < at { result.append(placed[next].0); next += 1 }
            }
            result.append(item)
        }
        result += placed[next...].map(\.0)
        var seen = Set<String>()
        return result.filter { seen.insert($0.key).inserted }
    }

    private func notifyChange() {
        onChange?()
        onOwnSongsChange?()
    }

    /// Shows saved by the earlier favorites list, once. Unfavoriting one afterwards stays removed.
    private func adoptVideoFavorites() -> Bool {
        let adopted = "videoFavorites.adopted.v1"
        guard !defaults.bool(forKey: adopted) else { return false }
        defaults.set(true, forKey: adopted)
        guard let data = defaults.data(forKey: "videoFavorites"),
              let shows = try? JSONDecoder().decode([VideoFavorite].self, from: data) else { return false }
        // One insertion for all of them: each would rebuild the lookup above.
        var seen = Set<String>(), added: [FavoriteItem] = []
        for show in shows.reversed() {
            let video = FavoriteVideo(origin: show.origin, sourceKey: show.sourceKey, sourceName: show.sourceName, videoID: show.videoID, videoName: show.name, poster: show.poster, posterHeaders: show.posterHeaders ?? [:], year: show.year)
            let item = FavoriteItem.video(video)
            guard !contains(item), seen.insert(item.key).inserted else { continue }
            added.append(item)
        }
        guard !added.isEmpty else { return false }
        items.insert(contentsOf: added.reversed(), at: 0)
        return true
    }

    public func contains(_ item: FavoriteItem) -> Bool {
        if case .live(let channel) = item {
            return liveIDs.contains(channel.id)
                || (LiveCatalog.isRoomAddress(channel.url) && liveURLs.contains(channel.url))
        }
        return lookupKeys.contains(item.key)
    }

    public func toggle(_ item: FavoriteItem) {
        let removed: Bool
        var removedKey: String?
        if let index = items.firstIndex(where: { $0.matches(item) }) { removedKey = items.remove(at: index).key; removed = true }
        else { items.insert(item, at: 0); removed = false }
        persist()
        notifyChange()
        if let removedKey { forgetShelves([removedKey]) }
        if case .music(let track) = item { Self.musicToggled?(track, !removed) }
    }

    /// Removes several favorites at once (#8922), saved and synced as one change.
    public func remove(_ gone: [FavoriteItem]) {
        let keys = Set(gone.map(\.key))
        let removed = items.filter { keys.contains($0.key) }
        guard !removed.isEmpty else { return }
        items.removeAll { keys.contains($0.key) }
        persist()
        notifyChange()
        forgetShelves(keys)
        for case .music(let track) in removed { Self.musicToggled?(track, false) }
    }

    /// Another source's copy of a favorite takes its place (#4775): the title keeps its place in the list,
    /// its pin and its folders, instead of the new copy landing on top while the dead one stays behind.
    /// A copy already favorited elsewhere folds into this place. False when `old` isn't a favorite, or
    /// `new` is the same favorite.
    @discardableResult public func replace(_ old: FavoriteItem, with new: FavoriteItem) -> Bool {
        guard let index = items.firstIndex(where: { $0.matches(old) }), items[index].key != new.key else { return false }
        let oldKey = items[index].key
        var next = items.enumerated().filter { $0.offset == index || !$0.element.matches(new) }.map(\.element)
        guard let place = next.firstIndex(where: { $0.matches(old) }) else { return false }
        next[place] = new
        items = next
        rekeyShelves([oldKey: new.key])
        persist()
        notifyChange()
        return true
    }

    /// Adds rooms not yet among the favorites after them, in the given order, as one change (#7421). A room counts as
    /// there whatever user or quality its address carries. At most `limit` are added.
    public func addLive(_ channels: [Channel], limit: Int) -> (added: Int, left: Int) {
        func room(_ channel: Channel) -> String {
            LiveCatalog.isRoomAddress(channel.url) ? (channel.url.scheme?.lowercased() ?? "") + "/" + channel.url.lastPathComponent : channel.id
        }
        var seen = Set(liveChannels.map(room))
        let fresh = channels.filter { seen.insert(room($0)).inserted }
        let added = fresh.prefix(limit)
        guard !added.isEmpty else { return (0, fresh.count) }
        items.append(contentsOf: added.map { FavoriteItem.live($0) })
        persist()
        notifyChange()
        return (added.count, fresh.count - added.count)
    }

    /// Drops live channels saved from removed subscriptions. `sourceID` covers favorites saved by current builds;
    /// `channelIDs` is the fallback for older favorites saved before channels carried their source (#5655). Only
    /// favorites with no source are matched by address, so a channel re-liked from another source is left alone.
    public func removeLive(sourceIDs: Set<String> = [], channelIDs: Set<String> = []) {
        guard !sourceIDs.isEmpty || !channelIDs.isEmpty else { return }
        var gone = Set<String>()
        items.removeAll { item in
            guard case .live(let channel) = item else { return false }
            let drop = channel.sourceID.map(sourceIDs.contains) ?? channelIDs.contains(channel.id)
            if drop { gone.insert(item.key) }
            return drop
        }
        guard !gone.isEmpty else { return }
        persist()
        notifyChange()
        forgetShelves(gone)
    }

    /// Called after the listener likes (true) or unlikes a song: a song of their own server is starred there (#4817).
    @ObservationIgnored public static var musicToggled: (@MainActor (MusicTrack, Bool) -> Void)?

    /// Likes or unlikes a song as its server's stars say, without `musicToggled`, which would star it back.
    public func setLiked(_ track: MusicTrack, _ liked: Bool) {
        let item = FavoriteItem.music(track)
        let index = items.firstIndex { $0.matches(item) }
        guard liked != (index != nil) else { return }
        var removedKey: String?
        if let index { removedKey = items.remove(at: index).key } else { items.insert(item, at: 0) }
        persist()
        notifyChange()
        if let removedKey { forgetShelves([removedKey]) }
    }

    /// Every item by its key, as iCloud sync compares them: all but own songs, which `ownSongSyncValues` carries.
    public var syncValues: [String: FavoriteItem] {
        Dictionary(items.filter { !$0.isOwnSong }.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Liked songs of the listener's own servers and folders, by their keys, for their own iCloud key.
    public var ownSongSyncValues: [String: MusicTrack] {
        Dictionary(items.compactMap { item in
            if case .music(let track) = item, track.isOwn { (item.key, track) } else { nil }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The list merged with other devices': the newest change first; items changed at the same moment keep this device's order.
    /// Own songs, synced apart, keep their places among the rest.
    public func adopt(_ synced: [CloudSyncItem<FavoriteItem>]) {
        let order = items.map(\.key)
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let base = synced.filter { !$0.value.isOwnSong }.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value)
        items = Self.interleave(base, own: items.filter(\.isOwnSong), order: order)
        persist()
    }

    /// Own songs merged with other devices': ones liked elsewhere at the top, newest first; the rest where they were.
    public func adoptOwnSongs(_ synced: [CloudSyncItem<MusicTrack>]) {
        let order = items.map(\.key)
        let own = Self.newestFirst(synced, local: order).filter(\.isOwn).map { FavoriteItem.music($0) }
        items = Self.interleave(items.filter { !$0.isOwnSong }, own: own, order: order)
        persist()
    }

    /// Shows and episodes saved from a subscription whose address changed (#982), under the new address.
    public func moveOrigin(from old: URL, to new: URL) {
        var changed = false
        func move(_ video: FavoriteVideo) -> FavoriteVideo {
            guard video.origin.absoluteString == old.absoluteString else { return video }
            changed = true
            var video = video
            video.origin = new
            return video
        }
        let next = items.map { item -> FavoriteItem in
            switch item {
            case .video(let video): return .video(move(video))
            case .episode(var episode): episode.video = move(episode.video); return .episode(episode)
            default: return item
            }
        }
        guard changed else { return }
        let moved = Dictionary(zip(items, next).compactMap { $0.key != $1.key ? ($0.key, $1.key) : nil }, uniquingKeysWith: { first, _ in first })
        let movedScopes = Dictionary(zip(items, next).compactMap { old, new -> (String, String)? in
            guard let from = old.watchScope, let to = new.watchScope, from != to else { return nil }
            return (from, to)
        }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        items = next.filter { seen.insert($0.key).inserted }
        rekeyShelves(moved)
        rekeyTypes(movedScopes)
        persist()
        notifyChange()
    }

    /// The lists a backup restored, in their order (#3049).
    public func restore(_ items: [FavoriteItem], collections: [MusicCollection], artists: [MusicLikedArtist]? = nil) {
        var seen = Set<String>(), seenCollections = Set<String>()
        self.items = items.filter { seen.insert($0.key).inserted }
        musicCollections = collections.filter { seenCollections.insert($0.id).inserted }
        persist()
        persistCollections()
        notifyChange()
        onCollectionsChange?()
        if let artists {
            var seenArtists = Set<String>()
            musicArtists = artists.filter { seenArtists.insert($0.id).inserted }
            persistArtists()
            onArtistsChange?()
        }
    }

    public func items(_ kind: FavoriteKind) -> [FavoriteItem] { items.filter { $0.kind == kind } }

    /// The kinds that have favorites, in the Favorites page's section order: what its filter offers.
    public var kinds: [FavoriteKind] {
        let present = Set(items.map(\.kind))
        return FavoriteKind.allCases.filter(present.contains)
    }

    public var liveChannels: [Channel] {
        items.compactMap { if case .live(let channel) = $0 { channel } else { nil } }
    }

    /// The songs saved with Like, newest first, which Liked Songs plays as one list.
    public var musicTracks: [MusicTrack] {
        items.compactMap { if case .music(let track) = $0 { liked(track) } else { nil } }
    }

    /// A liked song with the cover and IDs found for it since it was liked (#3865); any other song as it is.
    public func liked(_ track: MusicTrack) -> MusicTrack { widened[track.id] ?? track }

    /// Keeps a fuller copy of a liked song: one that adds a cover or a catalog. True when it was kept.
    @discardableResult public func widen(_ track: MusicTrack) -> Bool {
        guard track.source == nil,
              case .music(let saved)? = items.first(where: { $0.matches(.music(track)) }) else { return false }
        let known = liked(saved)
        guard known.artwork == nil && track.artwork != nil || !Set(track.ids.keys).isSubset(of: known.ids.keys) else { return false }
        var fuller = known
        fuller.artwork = known.artwork ?? track.artwork
        fuller.ids.merge(track.ids) { old, _ in old }
        fuller.duration = known.duration ?? track.duration
        fuller.album = known.album ?? track.album
        widened[track.id] = fuller
        persistWidened()
        return true
    }

    /// Forgets fuller copies of songs no longer liked.
    private func pruneWidened() {
        guard !widened.isEmpty else { return }
        let liked = Set(items.compactMap { if case .music(let track) = $0 { track.id } else { nil } })
        let kept = widened.filter { liked.contains($0.key) }
        if kept.count != widened.count { widened = kept; persistWidened() }
    }

    func saveTypes() {
        guard database != nil else { defaults.set(types.mapValues(\.rawValue), forKey: Self.typesKey); return }
        guard let data = try? JSONEncoder().encode(types) else { return }
        save(values: [("favoriteTypes", data)])
    }

    func saveHomeFolder() {
        guard database != nil else { defaults.set(homeFolderID, forKey: Self.homeFolderKey); return }
        save(values: [("favoriteHomeFolder", homeFolderID.flatMap { try? JSONEncoder().encode($0) })])
    }

    func savePins() {
        guard database != nil else { defaults.set(pins, forKey: Self.pinsKey); return }
        save([pinRows.changes(pins)])
    }

    func saveFolders() {
        guard database != nil else { enqueue(folders, Self.foldersKey); return }
        save([folderRows.changes(folders)])
    }

    private func persistWidened() {
        guard database != nil else { enqueue(widened, Self.widenedKey); return }
        save([widenedRows.changes(widened.values.sorted { $0.id < $1.id })])
    }

    /// A snapshot taken here, encoded (and, on Apple TV, compressed) and saved on `writer`: a liked
    /// list of thousands was encoded whole on the main actor at every like. Only the defaults keys:
    /// with a database the rows are written in `save`'s transaction, on the spot.
    private func enqueue<Value: Encodable & Sendable>(_ value: Value, _ key: String) {
        let defaults = defaults, compresses = compresses
        Self.writer.async {
            if let data = try? JSONEncoder().encode(value) { Storage.save(data, defaults, key, compressed: compresses) }
        }
    }

    /// For leaving the app: everything queued on `writer` is saved when this returns.
    public func waitForPendingWrites() { Self.writer.sync {} }

    /// `waitForPendingWrites` without blocking the caller, for a background transition that can await it.
    public func flushPersistence() async {
        await withCheckedContinuation { continuation in
            Self.writer.async { continuation.resume() }
        }
    }

    public func contains(_ collection: MusicCollection) -> Bool { musicCollections.contains { $0.id == collection.id } }

    /// Liked Albums & Playlists as the page shows them: the ones moved to the top in that order, then the rest
    /// newest first (#6938). An album liked since goes to the top, as it always has.
    public var orderedMusicCollections: [MusicCollection] {
        let liked = Set(musicCollections.map(\.id))
        let placed = collectionOrder.filter { liked.contains($0) }
        let rank = Dictionary(placed.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let fresh = musicCollections.filter { rank[$0.id] == nil }
        let moved = musicCollections.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        return fresh + moved
    }

    /// Moves a liked album or playlist to the top of Liked Albums & Playlists (#6938).
    public func moveMusicCollectionToTop(_ collection: MusicCollection) {
        guard musicCollections.contains(where: { $0.id == collection.id }) else { return }
        let ids = orderedMusicCollections.map(\.id).filter { $0 != collection.id }
        collectionOrder = [collection.id] + ids
        persistCollectionOrder()
    }

    /// Likes an album or playlist, to the top, or unlikes it.
    public func toggle(_ collection: MusicCollection) {
        if let index = musicCollections.firstIndex(where: { $0.id == collection.id }) { musicCollections.remove(at: index) }
        else { musicCollections.insert(collection, at: 0) }
        persistCollections()
        onCollectionsChange?()
    }

    private func persistCollections() {
        guard database != nil else { enqueue(musicCollections, Self.collectionsKey); return }
        save([collectionRows.changes(musicCollections)])
    }

    private func persistCollectionOrder() {
        guard database != nil else { enqueue(collectionOrder, Self.collectionOrderKey); return }
        save([collectionOrderRows.changes(collectionOrder)])
    }

    private func persistArtists() {
        guard database != nil else { enqueue(musicArtists, Self.artistsKey); return }
        save([artistRows.changes(musicArtists)])
    }

    // MARK: Several songs at once (#2022, #4486)

    /// Likes the songs not liked yet, at the top in the order given: one save and one sync for all of them.
    /// Returns how many were added.
    @discardableResult public func like(_ tracks: [MusicTrack]) -> Int {
        var seen = Set<String>()
        let added = tracks.map { FavoriteItem.music($0) }.filter { item in !contains(item) && seen.insert(item.key).inserted }
        guard !added.isEmpty else { return 0 }
        items.insert(contentsOf: added, at: 0)
        persist()
        notifyChange()
        for case .music(let track) in added { Self.musicToggled?(track, true) }
        return added.count
    }

    /// Unlikes these songs at once. Returns how many were removed.
    @discardableResult public func unlike(_ tracks: [MusicTrack]) -> Int {
        let keys = Set(tracks.map { FavoriteItem.music($0).key })
        let removed = items.filter { keys.contains($0.key) }
        guard !removed.isEmpty else { return 0 }
        items.removeAll { keys.contains($0.key) }
        persist()
        notifyChange()
        forgetShelves(Set(removed.map(\.key)))
        for case .music(let track) in removed { Self.musicToggled?(track, false) }
        return removed.count
    }

    // MARK: Liked artists (#5389)

    public func contains(artist name: String) -> Bool {
        let id = MusicLikedArtist.key(name)
        return musicArtists.contains { $0.id == id }
    }

    /// Likes an artist, to the top, or unlikes them.
    public func toggle(artist: MusicLikedArtist) {
        if let index = musicArtists.firstIndex(where: { $0.id == artist.id }) { musicArtists.remove(at: index) }
        else { musicArtists.insert(artist, at: 0) }
        persistArtists()
        onArtistsChange?()
    }

    /// A liked artist's picture, once their page has found one; one save, no sync stamp of its own beyond the change.
    public func setArtwork(_ artwork: URL, forArtist name: String) {
        let id = MusicLikedArtist.key(name)
        guard let index = musicArtists.firstIndex(where: { $0.id == id }), musicArtists[index].artwork != artwork else { return }
        musicArtists[index].artwork = artwork
        persistArtists()
        onArtistsChange?()
    }

    // MARK: iCloud sync of liked albums, playlists and artists (#4851, #5389)

    public var collectionSyncValues: [String: MusicCollection] {
        Dictionary(musicCollections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var artistSyncValues: [String: MusicLikedArtist] {
        Dictionary(musicArtists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Liked albums and playlists merged with other devices': the newest change first, as `adopt` orders favorites.
    public func adoptCollections(_ synced: [CloudSyncItem<MusicCollection>]) {
        musicCollections = Self.newestFirst(synced, local: musicCollections.map(\.id))
        persistCollections()
    }

    public func adoptArtists(_ synced: [CloudSyncItem<MusicLikedArtist>]) {
        musicArtists = Self.newestFirst(synced, local: musicArtists.map(\.id))
        persistArtists()
    }

    private static func newestFirst<Value>(_ synced: [CloudSyncItem<Value>], local: [String]) -> [Value] {
        let rank = Dictionary(local.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return synced.sorted { lhs, rhs in
            if lhs.stamp != rhs.stamp { return lhs.stamp > rhs.stamp }
            return (rank[lhs.id] ?? Int.max, lhs.id) < (rank[rhs.id] ?? Int.max, rhs.id)
        }.map(\.value)
    }

    private func persist() {
        pruneWidened()
        guard database != nil else { persistLegacy(); return }
        save([itemRows.changes(items)])
    }

    /// The favorites as the defaults keys keep them, own songs apart: the whole list, every save.
    /// Snapshots taken here; the encoding and saving run on `writer`, in order, so a later like's
    /// list can never be overwritten by an earlier one's write landing after it.
    private func persistLegacy() {
        let document = FavoriteDocument(version: 2, items: items.filter { !$0.isOwnSong })
        let own = items.compactMap { item -> MusicTrack? in if case .music(let track) = item, track.isOwn { track } else { nil } }
        let ownDocument = own.isEmpty ? nil : FavoriteOwnDocument(tracks: own, order: items.map(\.key))
        let defaults = defaults, compresses = compresses
        persistGeneration &+= 1
        let generation = persistGeneration
        Self.writer.async { [weak self] in
            let problem: String?
            do {
                Storage.save(try JSONEncoder().encode(document), defaults, Self.storageKey, compressed: compresses)
                if let ownDocument {
                    Storage.save(try JSONEncoder().encode(ownDocument), defaults, Self.ownKey, compressed: compresses)
                } else {
                    Storage.remove(defaults, Self.ownKey)
                }
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            Task { @MainActor [weak self] in
                guard let self, self.persistGeneration == generation else { return }
                self.persistenceError = problem
            }
        }
    }

    /// Writes what changed of the lists (and the small `values`: a nil data takes the value away) in one
    /// transaction, on the spot: a favorite changes at a tap or a sync, not every few seconds as Continue
    /// Watching does, and `persistenceError` says at once whether it was saved. A save that fails is rolled
    /// back and its lists written whole the next time (`DownloadIndex.List`).
    private func save(_ changes: [DownloadIndex.Changes] = [], values: [(key: String, data: Data?)] = []) {
        guard let database = currentDatabase() else {
            // The file went and could not be made again: the defaults keys keep everything from now on, whole,
            // so the next launch copies the lists as they are, not as the keys last held them.
            writeLegacyAll()
            return
        }
        do {
            try database.write { db in
                for change in changes { try change.apply(db) }
                for value in values { try Self.writeValue(value.key, value.data, db) }
            }
            persistenceError = nil
        } catch {
            for change in changes { change.failed() }
            persistenceError = error.localizedDescription
            Diagnostics.shared.record(.error, "database", "favorites save failed: \(error)")
        }
    }

    private static func writeValue(_ key: String, _ data: Data?, _ db: Database.Connection) throws {
        if let data {
            try db.execute("INSERT OR REPLACE INTO favorite_values(key, value) VALUES (?, ?)", [.text(key), .blob(data)])
        } else {
            try db.execute("DELETE FROM favorite_values WHERE key = ?", [.text(key)])
        }
    }

    /// The database while its file is there. When it went with its folder (the profile's folder removed, or
    /// Caches cleared on Apple TV) a new file, into which everything held is written whole in the transaction
    /// that notes the stores copied: what the app holds is what there is, and a failure there notes nothing.
    /// Nil when no new file could be made or written: the defaults keys take over (`save`).
    private func currentDatabase() -> Database? {
        guard let open = database else { return nil }
        if FileManager.default.fileExists(atPath: open.url.path) { return open }
        database = nil
        guard let url = databaseURL, let fresh = UserDatabase.open(url) else { return nil }
        let lists: [any DownloadIndex.Resettable] = [itemRows, collectionRows, collectionOrderRows, artistRows,
                                                     widenedRows, pinRows, folderRows]
        for list in lists { list.reset() }
        let changes = allChanges()
        do {
            try fresh.write { db in
                for name in Self.storeNames { try UserDatabase.importOnce(name, db) {} }
                for change in changes { try change.apply(db) }
                try Self.writeValue("favoriteTypes", try JSONEncoder().encode(types), db)
                try Self.writeValue("favoriteHomeFolder", homeFolderID.flatMap { try? JSONEncoder().encode($0) }, db)
            }
        } catch {
            for change in changes { change.failed() }
            Diagnostics.shared.record(.error, "database", "favorites not written into the new file: \(error)")
            return nil
        }
        database = fresh
        return fresh
    }

    /// Every list as it stands, against what was last written.
    private func allChanges() -> [DownloadIndex.Changes] {
        [itemRows.changes(items), collectionRows.changes(musicCollections), collectionOrderRows.changes(collectionOrder),
         artistRows.changes(musicArtists), widenedRows.changes(widened.values.sorted { $0.id < $1.id }),
         pinRows.changes(pins), folderRows.changes(folders)]
    }

    /// Every list and value into the defaults keys, as a build without the database keeps them.
    private func writeLegacyAll() {
        persistLegacy()
        if let data = try? JSONEncoder().encode(musicCollections) { Storage.save(data, defaults, Self.collectionsKey, compressed: compresses) }
        if let data = try? JSONEncoder().encode(collectionOrder) { Storage.save(data, defaults, Self.collectionOrderKey, compressed: compresses) }
        if let data = try? JSONEncoder().encode(musicArtists) { Storage.save(data, defaults, Self.artistsKey, compressed: compresses) }
        if let data = try? JSONEncoder().encode(widened) { Storage.save(data, defaults, Self.widenedKey, compressed: compresses) }
        defaults.set(pins, forKey: Self.pinsKey)
        if let data = try? JSONEncoder().encode(folders) { Storage.save(data, defaults, Self.foldersKey, compressed: compresses) }
        defaults.set(types.mapValues(\.rawValue), forKey: Self.typesKey)
        defaults.set(homeFolderID, forKey: Self.homeFolderKey)
    }

    /// Where the lists are kept without a database. tvOS aborts an app whose user defaults pass about 1 MB in all, and liked songs grow
    /// without bound: 5,000 synced songs come to about 1.8 MB of JSON, enough by themselves to stop the TV app at every
    /// launch, as long playlists did (#6152). Apple TV keeps them LZFSE-compressed (songs compress about 5:1) under
    /// `<key>.lzfse`, beside the compressed playlists, and keeps the last copy that fitted rather than save one that
    /// would still be too big. Liked songs synced from other devices stay under the limit: iCloud carries the favorites
    /// in one value of at most `CloudSync.valueLimit` (256 KB) compressed. iCloud sync works on the lists, not on these keys, and is unchanged; other platforms keep
    /// the JSON keys.
    enum Storage {
        /// The most one compressed list may take in Apple TV's defaults.
        static let compressedLimit = 384 * 1024

        static func compressedKey(_ key: String) -> String { key + ".lzfse" }

        /// The list's JSON: from the compressed key when there is one, else from the JSON key an earlier version saved.
        static func data(_ defaults: UserDefaults, _ key: String) -> Data? {
            if let packed = defaults.data(forKey: compressedKey(key)),
               let data = try? (packed as NSData).decompressed(using: .lzfse) as Data {
                return data
            }
            return defaults.data(forKey: key)
        }

        static func hasJSON(_ defaults: UserDefaults, _ keys: [String]) -> Bool {
            keys.contains { defaults.object(forKey: $0) != nil }
        }

        static func save(_ data: Data, _ defaults: UserDefaults, _ key: String, compressed: Bool) {
            guard compressed else { defaults.set(data, forKey: key); return }
            guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
            guard packed.count <= compressedLimit else {
                Diagnostics.shared.record(.warning, "favorites", "\(key) is \(packed.count) bytes compressed, over the \(compressedLimit) byte limit; not saved")
                return
            }
            defaults.set(packed, forKey: compressedKey(key))
            // The JSON copy an earlier version saved goes, so the two never take room together.
            defaults.removeObject(forKey: key)
        }

        static func remove(_ defaults: UserDefaults, _ key: String) {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: compressedKey(key))
        }
    }
}
