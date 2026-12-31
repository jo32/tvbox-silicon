import Foundation

/// Where one profile keeps its bookshelf (#7599): the books on it with where reading or listening stopped, bookmarks and
/// new-chapter counts, and the sources found and pinned for each book. The main profile's stay where the Novels section
/// always kept them (`NovelLibrary.root`) and every other profile starts empty, as comics do (`MangaProfileStorage`).
/// Book sources, the reader's settings and the books' saved text stay the device's.
public struct NovelProfileStorage: Hashable, Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var main: NovelProfileStorage { NovelProfileStorage(root: NovelLibrary.root) }

    /// Another profile's, inside the folder it keeps its other files in.
    public static func profile(folder: URL) -> NovelProfileStorage {
        NovelProfileStorage(root: folder.appending(path: "Novels", directoryHint: .isDirectory))
    }

    public func load<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        (try? Data(contentsOf: root.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    public func save<T: Encodable>(_ value: T, as name: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: root.appendingPathComponent(name), options: .atomic) }
    }

    public func shelf() -> [NovelLibrary.ShelfBook] {
        let file = root.appendingPathComponent("shelf.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        if let saved = try? JSONDecoder().decode([NovelLibrary.ShelfBook].self, from: data) {
            return NovelLibrary.distinct(saved)
        }
        // A shelf that is there but can't be decoded — truncated by a crash, or written by a
        // newer build — is not an empty shelf: set its bytes aside before the next save
        // writes a new shelf over them, as the download lists do (`DamagedFile`).
        if !data.isEmpty {
            DamagedFile.setAside(file)
            Diagnostics.shared.record(.warning, "novel", "saved shelf can't be decoded; set aside")
        }
        return []
    }

    public func save(shelf: [NovelLibrary.ShelfBook]) { save(shelf, as: "shelf.json") }

    /// Takes a backup's shelf into one that isn't open. Returns the books it no longer holds.
    public func restore(_ backup: [NovelLibrary.ShelfBook], mode: BackupMode) -> [NovelLibrary.ShelfBook] {
        let local = shelf()
        let (next, removed) = BackupShelves.books(local, backup, mode: mode)
        guard next != local else { return [] }
        save(shelf: next)
        return removed
    }

    /// The removed books whose saved text can go: text is kept once per book for the whole device, and an imported
    /// book's is its only copy, so a book still on any of `kept` keeps it.
    public static func unused(_ removed: [NovelBook], kept: [NovelLibrary.ShelfBook]) -> [NovelBook] {
        let used = Set(kept.map(\.book.id))
        return removed.filter { !used.contains($0.id) }
    }
}

extension Profiles {
    public func novelStorage(for profile: Profile) -> NovelProfileStorage {
        folder(for: profile).map(NovelProfileStorage.profile(folder:)) ?? .main
    }
}
