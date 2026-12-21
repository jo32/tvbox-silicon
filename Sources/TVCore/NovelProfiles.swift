import Foundation

/// Where one profile keeps its books (#7599): the bookshelf (where reading stopped in each book, its bookmarks), the
/// Change Source lists found for the shelf's books, and the book source lists with the viewer's switches, all in one
/// folder. A book read or a list added in one profile is never shown in another, as with its videos and its comics.
///
/// The main profile's books stay where the Novels section always kept them (`NovelLibrary.root`), so nothing moves on
/// update and every other profile starts empty. What isn't anyone's own stays the device's: the saved chapter text and
/// the text of books imported from files (`NovelBooks`), each source's own runtime data, the reader's look and its
/// background picture, and added fonts.
public struct NovelProfileStorage: Hashable, Sendable {
    /// `shelf.json`, `found-sources.json`, and the book source lists (`lists.json`, `switches.json`, `offers.json`,
    /// `Lists/`).
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The main profile's: where the Novels section always kept them.
    public static var main: NovelProfileStorage { NovelProfileStorage(root: NovelLibrary.root) }

    /// Another profile's, in the folder it keeps its other files in (`Profiles.folder(for:)`): deleting the profile
    /// deletes them with it.
    public static func profile(folder: URL) -> NovelProfileStorage {
        NovelProfileStorage(root: folder.appending(path: "Novels", directoryHint: .isDirectory))
    }

    /// Every profile's book folder. A book's saved text is kept by the book for the whole device, so taking the book off
    /// one profile's shelf leaves the text while another profile's shelf still has it. Set by the app; tests and the
    /// probe have one profile.
    @MainActor public static var profileRoots: @MainActor () -> [URL] = { [] }
}

extension Profiles {
    /// Where the profile keeps its books (#7599).
    public func novelStorage(for profile: Profile) -> NovelProfileStorage {
        folder(for: profile).map(NovelProfileStorage.profile(folder:)) ?? .main
    }
}

extension NovelLibrary {
    /// A file of a profile's book folder (`NovelProfileStorage.root`), as `save(_:as:in:)` wrote it.
    public static func load<T: Decodable>(_ name: String, as type: T.Type, in folder: URL) -> T? {
        try? JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(name)))
    }

    public static func save<T: Encodable>(_ value: T, as name: String, in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: folder.appendingPathComponent(name), options: .atomic) }
    }

    /// A profile's bookshelf as saved, each book once: empty for a profile that never read one.
    public static func shelf(in folder: URL) -> [ShelfBook] {
        distinct(load("shelf.json", as: [ShelfBook].self, in: folder) ?? [])
    }

    /// Whether the shelf of one of `folders` (other than `mine`, when given) may still hold `book` (#7599): its saved
    /// text, and an imported book's only copy, then stay when it leaves a shelf.
    public static func shelved(_ book: NovelBook, in folders: [URL], besides mine: URL? = nil) -> Bool {
        heldBooks(in: folders, besides: mine).map { $0.contains(book.id) } ?? true
    }

    /// The books (by `NovelBook.id`) on the shelves of `folders` other than `mine`, each shelf read once; nil when a shelf
    /// file is there but can't be read, since it may hold any book and nothing is cleared on a guess. The saved text is
    /// this device's alone (it isn't synced), and so are the profiles' folders, so the profiles here are all that can
    /// need it.
    static func heldBooks(in folders: [URL], besides mine: URL? = nil) -> Set<String>? {
        let own = mine?.standardizedFileURL
        var held = Set<String>()
        for folder in folders where folder.standardizedFileURL != own {
            let file = folder.appendingPathComponent("shelf.json")
            guard let data = try? Data(contentsOf: file) else {
                // No shelf yet: a profile that never read a book. Any other failure to read it keeps every text.
                if FileManager.default.fileExists(atPath: file.path) { return nil }
                continue
            }
            guard let saved = try? JSONDecoder().decode([ShelfBook].self, from: data) else { return nil }
            held.formUnion(saved.map(\.book.id))
        }
        return held
    }

    /// The books whose saved text can go: those no profile's shelf here has (besides `mine`, the shelf they just left).
    @MainActor public static func unshelved(_ books: [NovelBook], besides mine: URL? = nil) -> [NovelBook] {
        guard let held = heldBooks(in: NovelProfileStorage.profileRoots(), besides: mine) else { return [] }
        return books.filter { !held.contains($0.id) }
    }
}

/// A profile's books in a backup (#7599): its shelf, its book source lists and its switches. The main profile's are the
/// document's own `bookShelf`, `bookLists` and `bookSwitches`, where every build reads them; another profile's ride in
/// its `ProfileBackup.novels`, which older builds skip.
public struct ProfileNovels: Codable, Sendable, Equatable {
    /// The shelf with where each book was left, as `BackupShelves.books` carries it.
    public var shelf: [NovelLibrary.ShelfBook] = []
    public var lists: [BackupBookList] = []
    /// Book sources switched against their list's default, by source key.
    public var switches: [String: Bool] = [:]

    public init(shelf: [NovelLibrary.ShelfBook] = [], lists: [BackupBookList] = [], switches: [String: Bool] = [:]) {
        self.shelf = shelf; self.lists = lists; self.switches = switches
    }

    enum CodingKeys: String, CodingKey { case shelf, lists, switches }

    /// Every part may be missing or hold items a newer build wrote: what can be read is restored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shelf = c.lossy(.shelf); lists = c.lossy(.lists); switches = c.value(.switches, [:])
    }

    /// What a backup carries of a profile's shelf and book source lists. The lists' sources are read first.
    public static func snapshot(shelf: [NovelLibrary.ShelfBook], sources: NovelSources) async -> ProfileNovels {
        await sources.loaded()
        return ProfileNovels(shelf: BackupShelves.books(shelf), lists: BackupSources.bookLists(of: sources),
                             switches: BackupSources.bookSwitches(of: sources))
    }

    /// Only the `picked` parts: the shelf with `.books`, the lists and switches with `.bookSources`.
    func only(_ picked: Set<BackupPart>) -> ProfileNovels {
        ProfileNovels(shelf: picked.contains(.books) ? shelf : [],
                      lists: picked.contains(.bookSources) ? lists : [], switches: picked.contains(.bookSources) ? switches : [:])
    }
}

extension BackupDocument {
    /// The main profile's books, in the document's own fields.
    public var mainNovels: ProfileNovels {
        get { ProfileNovels(shelf: bookShelf, lists: bookLists, switches: bookSwitches) }
        set { bookShelf = newValue.shelf; bookLists = newValue.lists; bookSwitches = newValue.switches }
    }

    /// The books on every profile's shelf (#7599): the main profile's, then each other's.
    public var bookCount: Int { bookShelf.count + profiles.reduce(0) { $0 + ($1.novels?.shelf.count ?? 0) } }
    /// Every profile's book source lists.
    public var bookListCount: Int { bookLists.count + profiles.reduce(0) { $0 + ($1.novels?.lists.count ?? 0) } }
}

/// The books of a profile that isn't open (#7599), read from and written to what it saved: for backups, which hold every
/// profile's. The open profile's go through `NovelStore`, so what is restored shows at once.
public struct NovelProfileLibrary: Sendable {
    public let storage: NovelProfileStorage
    public let sources: NovelSources

    public init(_ storage: NovelProfileStorage) {
        self.storage = storage
        sources = NovelSources(root: storage.root)
    }

    public var shelf: [NovelLibrary.ShelfBook] { NovelLibrary.shelf(in: storage.root) }

    public func snapshot() async -> ProfileNovels { await ProfileNovels.snapshot(shelf: shelf, sources: sources) }

    /// Takes in a backup's shelf; its lists go through `BackupSources.restoreNovels`, with `sources`. Returns the books
    /// that left the shelf.
    @discardableResult
    public func restoreShelf(_ novels: ProfileNovels, mode: BackupMode) -> [NovelLibrary.ShelfBook] {
        let current = shelf
        let (next, removed) = BackupShelves.books(current, novels.shelf, mode: mode)
        guard next != current else { return [] }
        NovelLibrary.save(next, as: "shelf.json", in: storage.root)
        return removed
    }
}
