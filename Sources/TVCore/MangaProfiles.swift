import Foundation

/// Where one profile keeps its comics (#7714, #7700): the shelf (favorites, Continue Reading, bookmarks, read marks and
/// new chapters) in the profile's `UserDatabase`, beside its Continue Watching, and its installed sources and source lists
/// in a folder of its own, beside its subscription copies. A comic read or a source added in one profile is never shown
/// in another, as with everything else a profile keeps.
///
/// The main profile's comics stay where the comic section always kept them (`MangaLibrary.root`, `UserDatabase.mainURL`),
/// so nothing moves on update and every other profile starts empty. What isn't anyone's own stays the device's: the
/// cached pages and covers, downloaded chapters (as downloaded videos are), and each source's own data by its key
/// (`MangaSourceData`: its settings and sign-in, as drive sign-ins are).
public struct MangaProfileStorage: Hashable, Sendable {
    /// `sources.json`, `repositories.json` and the sources' scripts; for the main profile also the shelf's JSON files of
    /// build 82 and earlier, which its database copied once.
    public let root: URL
    /// The `UserDatabase` file the shelf is kept in; nil keeps it in JSON files under `root`.
    public let database: URL?

    public init(root: URL, database: URL?) { self.root = root; self.database = database }

    /// The main profile's: where the comic section always kept them.
    public static var main: MangaProfileStorage { MangaProfileStorage(root: MangaLibrary.root, database: UserDatabase.mainURL) }

    /// Another profile's, in the folder it keeps its other files in (`Profiles.folder(for:)`): deleting the profile
    /// deletes them with it.
    public static func profile(folder: URL) -> MangaProfileStorage {
        MangaProfileStorage(root: folder.appending(path: "Manga", directoryHint: .isDirectory), database: UserDatabase.url(folder: folder))
    }
}

extension Profiles {
    /// Where the profile keeps its comics (#7714, #7700).
    public func mangaStorage(for profile: Profile) -> MangaProfileStorage {
        folder(for: profile).map(MangaProfileStorage.profile(folder:)) ?? .main
    }
}

/// A profile's comics in a backup (#7714, #7700): its shelf and its sources. The main profile's are the document's own
/// `comicFavorites`, `comicHistory`, `comicRepositories` and `comicSources`, where every build reads them; another
/// profile's ride in its `ProfileBackup.comics`, which older builds skip.
public struct ProfileComics: Codable, Sendable, Equatable {
    public var favorites: [MangaLibrary.Favorite] = []
    /// Continue Reading: where reading stopped in each comic.
    public var history: [MangaLibrary.Progress] = []
    public var repositories: [MangaRepository] = []
    public var sources: [BackupScript] = []

    public init(favorites: [MangaLibrary.Favorite] = [], history: [MangaLibrary.Progress] = [], repositories: [MangaRepository] = [],
                sources: [BackupScript] = []) {
        self.favorites = favorites; self.history = history; self.repositories = repositories; self.sources = sources
    }

    enum CodingKeys: String, CodingKey { case favorites, history, repositories, sources }

    /// Every list may be missing or hold items a newer build wrote: what can be read is restored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = c.lossy(.favorites); history = c.lossy(.history); repositories = c.lossy(.repositories); sources = c.lossy(.sources)
    }

    /// The comics on the shelf, each once.
    public var comicCount: Int { Set(favorites.map(\.id) + history.map(\.id)).count }
    public var sourceCount: Int { repositories.count + sources.count }

    /// What a backup carries of a profile's shelf and sources: the shelf as iCloud sync carries it (`BackupShelves`),
    /// each source with its script.
    public static func snapshot(shelf: MangaShelfState, sources: MangaSources) -> ProfileComics {
        ProfileComics(favorites: BackupShelves.comics(shelf.favorites), history: BackupShelves.comics(shelf.history),
                      repositories: sources.namedRepositories,
                      sources: sources.installed.map { BackupScript(name: $0.name, key: $0.key, origin: $0.origin, script: try? sources.code($0.key)) })
    }

    /// Only the `picked` parts: the shelf with `.comics`, the sources with `.comicSources`.
    func only(_ picked: Set<BackupPart>) -> ProfileComics {
        ProfileComics(favorites: picked.contains(.comics) ? favorites : [], history: picked.contains(.comics) ? history : [],
                      repositories: picked.contains(.comicSources) ? repositories : [], sources: picked.contains(.comicSources) ? sources : [])
    }
}

extension BackupDocument {
    /// The main profile's comics, in the document's own fields.
    public var mainComics: ProfileComics {
        get { ProfileComics(favorites: comicFavorites, history: comicHistory, repositories: comicRepositories, sources: comicSources) }
        set {
            comicFavorites = newValue.favorites; comicHistory = newValue.history
            comicRepositories = newValue.repositories; comicSources = newValue.sources
        }
    }
}

extension MangaShelfState {
    /// Takes in a backup's favorites and Continue Reading (`BackupShelves`). Favorites no longer on the shelf lose their
    /// new-chapter counts, and comics in neither list their read marks, as `MangaStore` keeps them. Returns which of the
    /// two lists changed.
    @discardableResult
    public mutating func restore(favorites backupFavorites: [MangaLibrary.Favorite], history backupHistory: [MangaLibrary.Progress],
                                 mode: BackupMode) -> (favorites: Bool, history: Bool) {
        let nextFavorites = BackupShelves.comics(favorites, backupFavorites, mode: mode)
        let nextHistory = BackupShelves.comics(history, backupHistory, mode: mode)
        let changed = (favorites: nextFavorites != favorites, history: nextHistory != history)
        if changed.favorites {
            favorites = nextFavorites
            updates.keep(Set(favorites.map(\.id)))
        }
        if changed.history { history = nextHistory }
        read.keep(only: Set(history.map(\.id) + favorites.map(\.id)))
        return changed
    }
}

/// The comics of a profile that isn't open (#7714, #7700), read from and written to what it saved: for backups, which
/// hold every profile's. The open profile's go through `MangaStore`, so what is restored shows at once.
@MainActor public struct MangaProfileLibrary {
    public let shelf: MangaShelfStore
    public let sources: MangaSources

    public init(_ storage: MangaProfileStorage) {
        shelf = MangaShelfStore(database: storage.database, legacyRoot: storage.root)
        sources = MangaSources(root: storage.root)
    }

    public func snapshot() -> ProfileComics { ProfileComics.snapshot(shelf: shelf.load(), sources: sources) }

    /// Takes in a backup's shelf; its sources go through `BackupSources.restoreComics`, with `sources`.
    public func restoreShelf(_ comics: ProfileComics, mode: BackupMode) {
        var state = shelf.load()
        state.restore(favorites: comics.favorites, history: comics.history, mode: mode)
        shelf.save(state)
        shelf.flush()
    }
}
