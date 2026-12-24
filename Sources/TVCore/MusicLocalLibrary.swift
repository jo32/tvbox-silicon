import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// A folder of music on this device (#2120, #4860): one picked in Files (iCloud Drive and external drives included) or
/// Finder, kept with a bookmark, or on iPhone and iPad the app's own Documents folder (Files' On My iPhone › Yingxia,
/// where shared and opened files land). Apple TV has no files to pick, and keeps none.
public struct MusicLocalFolder: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Where it was when last opened.
    public var path: String
    /// The system's bookmark: the picker's permission ends with the launch, and the bookmark carries it on. Nil for
    /// the app's Documents folder, which needs none.
    public var bookmark: Data?
    public var added: Date
    /// When its files were last indexed, and how many songs it had then.
    public var scanned: Date?
    public var songs: Int
    public init(id: String = UUID().uuidString, name: String, path: String, bookmark: Data?, added: Date = Date(), scanned: Date? = nil, songs: Int = 0) {
        self.id = id; self.name = name; self.path = path; self.bookmark = bookmark; self.added = added; self.scanned = scanned; self.songs = songs
    }
    public var isDocuments: Bool { id == MusicLocalLibrary.documentsID }
}

/// An artist in the local index: the songs credited to them.
public struct MusicLocalArtist: Identifiable, Hashable, Sendable {
    public var name: String
    public var songs: Int
    public var albums: Int
    public var id: String { name }
}

/// How an index run went.
public struct MusicLocalScanProgress: Equatable, Sendable {
    /// Audio files found so far, and those whose tags were read (new or changed ones only).
    public var found = 0
    public var read = 0
    public var toRead = 0
    public var finished = false
    public init() {}
}

/// The local folders and an index of their audio files in SQLite (`MusicOwnLibraries.database`): tags read with
/// AVFoundation once per file, again only when its size or date changes. Indexing runs in the background, a few files
/// at a time, writing a batch per transaction, so a library of 10,000 files takes neither the main thread nor much
/// memory. Its songs belong to `MusicPlatform.local`, their ID the folder's ID and the file's path inside it.
public final class MusicLocalLibrary: @unchecked Sendable {
    public static let shared = MusicLocalLibrary(database: MusicOwnLibraries.database)
    /// Posted on the main queue after a folder is added or removed, or an index run changed the songs.
    public static let changed = Notification.Name("MusicLocalLibraryChanged")
    public static let documentsID = "documents"

    let database: Database?
    private let lock = NSLock()
    private var loaded: [MusicLocalFolder]?
    /// Folders opened this launch, with their access started; kept while the folder is in the list, since the player
    /// reads a file long after it was indexed.
    private var opened: [String: (url: URL, scoped: Bool)] = [:]
    private var scanning: Task<Void, Never>?
    /// The folders the running scan covers. A request that arrives during a scan
    /// and names folders outside this set is not covered by it and runs after it, instead of being dropped.
    private var scanningIDs: Set<String> = []
    private var lastScan: Date?

    init(database: Database?) { self.database = database }

    /// Whether this device can have local folders: not Apple TV.
    public static var isAvailable: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    // MARK: Folders

    /// The folders: on iPhone and iPad the app's Documents folder first, then those added, oldest first.
    public var folders: [MusicLocalFolder] {
        lock.withLock {
            if loaded == nil {
                let rows = (try? database?.read { db in try db.query("SELECT folder FROM folders ORDER BY ord, id") { $0.data(0) } }) ?? nil
                var folders = (rows ?? []).compactMap { $0.flatMap { try? JSONDecoder().decode(MusicLocalFolder.self, from: $0) } }
                #if os(iOS)
                if !folders.contains(where: \.isDocuments) {
                    folders.insert(MusicLocalFolder(id: Self.documentsID, name: "", path: URL.documentsDirectory.path, bookmark: nil, added: .distantPast), at: 0)
                }
                #endif
                loaded = folders
            }
            return (loaded ?? []).map { folder in
                var folder = folder
                if folder.isDocuments { folder.name = L10n.text("On This Device") }
                return folder
            }
        }
    }

    public func folder(_ id: String) -> MusicLocalFolder? { folders.first { $0.id == id } }

    /// Adds a folder picked in the system's picker (picking a saved one again renews its bookmark) and indexes it.
    @discardableResult
    public func add(_ url: URL) throws -> MusicLocalFolder {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try LocalFolders.bookmarkData(url)
        let path = url.standardizedFileURL.path
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        var folder = folders.first { $0.path == path && !$0.isDocuments } ?? MusicLocalFolder(name: name, path: path, bookmark: bookmark)
        folder.bookmark = bookmark
        try save(folder)
        release(folder.id)
        return folder
    }

    public func remove(_ id: String) {
        guard id != Self.documentsID else { return }
        lock.withLock {
            try? database?.write { db in
                try db.execute("DELETE FROM folders WHERE id = ?", [.text(id)])
                try db.execute("DELETE FROM local_tracks WHERE folder = ?", [.text(id)])
            }
            loaded = loaded?.filter { $0.id != id }
        }
        release(id)
        notify()
    }

    private func save(_ folder: MusicLocalFolder) throws {
        let data = try JSONEncoder().encode(folder)
        try lock.withLock {
            var list = loaded ?? []
            if let index = list.firstIndex(where: { $0.id == folder.id }) { list[index] = folder } else { list.append(folder) }
            try database?.write { db in
                try db.execute("INSERT OR REPLACE INTO folders(id, ord, folder) VALUES (?, ?, ?)",
                               [.text(folder.id), .init(list.firstIndex { $0.id == folder.id } ?? 0), .blob(data)])
            }
            loaded = list
        }
        notify()
    }

    private func release(_ id: String) {
        if let open = lock.withLock({ opened.removeValue(forKey: id) }), open.scoped { open.url.stopAccessingSecurityScopedResource() }
    }

    private func notify() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    /// Where the folder is now, its access started.
    func url(of folder: MusicLocalFolder) throws -> URL {
        if let open = lock.withLock({ opened[folder.id] }) { return open.url }
        guard let bookmark = folder.bookmark else {
            #if os(iOS)
            return URL.documentsDirectory
            #else
            throw TVError.invalidURL
            #endif
        }
        var stale = false
        let url: URL
        do { url = try LocalFolders.resolve(bookmark, stale: &stale) } catch {
            throw TVError.unsupported(L10n.text("%@ can't be opened any more. Remove it and add it again.", folder.name))
        }
        let scoped = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? LocalFolders.bookmarkData(url) {
            var renewed = folder
            renewed.bookmark = fresh; renewed.path = url.standardizedFileURL.path
            try? save(renewed)
        }
        let kept = lock.withLock { () -> URL? in
            if let other = opened[folder.id] { return other.url }
            opened[folder.id] = (url, scoped)
            return nil
        }
        if let kept {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return kept
        }
        return url
    }

    // MARK: Indexing

    /// The file types indexed: the ones AVFoundation plays on this device (Ogg and Opus only where it can).
    public static let audioExtensions: Set<String> = {
        let always: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf"]
        let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))
        let maybe = ["ogg", "oga", "opus"].filter { ext in UTType(filenameExtension: ext).map { playable.contains($0.identifier) } ?? false }
        return always.union(maybe)
    }()

    static let coverNames = ["cover", "folder", "front", "album", "albumart", "albumartsmall"]
    static let imageExtensions = ["jpg", "jpeg", "png", "webp"]
    /// Files whose tags are read at once, and files written per transaction.
    static let concurrency = 4
    static let batch = 64

    /// Indexes every folder (or those named) unless one did within `minimumInterval`: new and changed files are read,
    /// files gone are dropped. One run at a time; asking during one waits for it, and a request naming folders that
    /// run does not cover (a folder added while a scan was already running) then runs its own, instead of waiting
    /// and being dropped: the added folder stayed unindexed until a manual Rescan, or a page opening after the
    /// throttle. Progress is reported on any queue.
    public func scan(_ ids: [String]? = nil, minimumInterval: TimeInterval = 0,
                     progress: (@Sendable (MusicLocalScanProgress) -> Void)? = nil) async {
        while true {
            let targets = folders.filter { ids?.contains($0.id) ?? true }
            enum Decision { case run(Task<Void, Never>), wait(Task<Void, Never>, covered: Bool), throttled }
            let decision: Decision = lock.withLock {
                if let running = scanning {
                    let covered = Set(targets.map(\.id)).isSubset(of: scanningIDs)
                    return .wait(running, covered: covered)
                }
                if minimumInterval > 0, let last = lastScan, Date().timeIntervalSince(last) < minimumInterval { return .throttled }
                // Made under the lock so no second caller can also see no scan running and start one beside it;
                // the detached task only blocks on the lock until this returns.
                let task = Task.detached(priority: .utility) { [self] in
                    var state = MusicLocalScanProgress()
                    var changed = false
                    for folder in targets where !Task.isCancelled {
                        do {
                            if try await index(folder, state: &state, progress: progress) { changed = true }
                        } catch {
                            Diagnostics.shared.record(.warning, "music", "local index failed: \(error)")
                        }
                    }
                    state.finished = true
                    progress?(state)
                    if changed { notify() }
                    // Here, not in the caller: whoever waits for this task must find it gone.
                    lock.withLock { scanning = nil; scanningIDs = []; lastScan = Date() }
                }
                scanning = task
                scanningIDs = Set(targets.map(\.id))
                return .run(task)
            }
            switch decision {
            case .throttled:
                return
            case .wait(let running, let covered):
                await running.value
                if covered { return }
            case .run(let task):
                await task.value
                return
            }
        }
    }

    public var isScanning: Bool { lock.withLock { scanning != nil } }

    /// One folder; true when its songs changed.
    private func index(_ folder: MusicLocalFolder, state: inout MusicLocalScanProgress,
                       progress: (@Sendable (MusicLocalScanProgress) -> Void)?) async throws -> Bool {
        guard let database else { return false }
        let root = try url(of: folder).resolvingSymlinksInPath()
        let started = Date()
        let known: [String: (size: Int, modified: Double, artwork: Bool)] = try database.read { db in
            var rows: [String: (size: Int, modified: Double, artwork: Bool)] = [:]
            _ = try db.query("SELECT path, size, modified, artwork FROM local_tracks WHERE folder = ?", [.text(folder.id)]) { row in
                if let path = row.string(0) { rows[path] = (row.int(1), row.double(2), row.int(3) != 0) }
            }
            return rows
        }
        let listing = Self.list(root)
        var pending: [MusicLocalFile] = []
        for file in listing.files {
            state.found += 1
            if let old = known[file.path], old.size == file.size, abs(old.modified - file.modified) < 1 {
                // A cover image dropped into the folder after the first scan changes no audio
                // file, so size and date alone would skip these songs for good and their
                // artwork flag would stay off. Read a coverless song again once its folder
                // has a cover, so the flag (and the album's cover) catches up.
                let directory = (file.path as NSString).deletingLastPathComponent
                if old.artwork || listing.covers[directory] == nil { continue }
            }
            pending.append(file)
        }
        let gone = Set(known.keys).subtracting(listing.files.map(\.path))
        state.toRead += pending.count
        progress?(state)
        var index = 0
        while index < pending.count, !Task.isCancelled {
            let slice = Array(pending[index..<min(index + Self.batch, pending.count)])
            index += slice.count
            let covers = listing.covers
            let entries = await withTaskGroup(of: MusicLocalEntry.self, returning: [MusicLocalEntry].self) { group in
                var results: [MusicLocalEntry] = [], next = 0
                while next < min(Self.concurrency, slice.count) {
                    let file = slice[next]; next += 1
                    group.addTask { await MusicLocalTags.read(file, root: root, covers: covers) }
                }
                for await entry in group {
                    results.append(entry)
                    if next < slice.count {
                        let file = slice[next]; next += 1
                        group.addTask { await MusicLocalTags.read(file, root: root, covers: covers) }
                    }
                }
                return results
            }
            try database.write { db in
                for entry in entries { try entry.insert(db, folder: folder.id) }
            }
            state.read += entries.count
            progress?(state)
        }
        if !gone.isEmpty {
            try database.write { db in
                for path in gone { try db.execute("DELETE FROM local_tracks WHERE folder = ? AND path = ?", [.text(folder.id), .text(path)]) }
            }
        }
        var updated = folder
        updated.scanned = Date()
        updated.songs = (try database.read { db in try db.scalar("SELECT COUNT(*) FROM local_tracks WHERE folder = ?", [.text(folder.id)]) }) ?? 0
        try save(updated)
        Diagnostics.shared.record(.info, "music", String(format: "local index: %d files, %d read, %d gone in %.1fs",
                                                         listing.files.count, pending.count, gone.count, Date().timeIntervalSince(started)))
        return !pending.isEmpty || !gone.isEmpty
    }

    /// The audio files under `root` (what Files and Finder hide left out), and which folders have a cover image.
    static func list(_ root: URL) -> (files: [MusicLocalFile], covers: [String: String]) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                      .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], [:]) }
        let base = root.pathComponents.count
        var files: [MusicLocalFile] = [], covers: [String: String] = [:]
        for case let url as URL in walker {
            autoreleasepool {
                let ext = url.pathExtension.lowercased()
                let parts = url.resolvingSymlinksInPath().pathComponents
                guard parts.count > base else { return }
                let path = parts.dropFirst(base).joined(separator: "/")
                if imageExtensions.contains(ext) {
                    let name = url.deletingPathExtension().lastPathComponent.lowercased()
                    let directory = parts.dropFirst(base).dropLast().joined(separator: "/")
                    if coverNames.contains(name) || name.hasPrefix("albumart"), covers[directory] == nil { covers[directory] = url.lastPathComponent }
                    return
                }
                guard audioExtensions.contains(ext), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return }
                let cloudOnly = values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current
                files.append(MusicLocalFile(path: path, size: values.fileSize ?? 0,
                                            modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0, downloaded: !cloudOnly))
            }
        }
        return (files, covers)
    }

    // MARK: Reading the index

    static let columns = "id, title, artist, album, album_artist, track, disc, year, duration, artwork"

    static func track(_ row: Database.Row) -> MusicTrack? {
        guard let id = row.string(0), let title = row.string(1) else { return nil }
        let artist = row.string(2) ?? "", album = row.string(3) ?? "", albumArtist = row.string(4) ?? ""
        var track = MusicTrack(platform: .local, songID: id, title: title, artists: artist.isEmpty ? [] : [artist],
                               album: album, duration: row.isNull(8) ? nil : row.double(8),
                               artwork: row.int(9) != 0 ? MusicOwnArtwork.local(id) : nil)
        track.year = row.isNull(7) ? nil : row.int(7)
        if !album.isEmpty { track.albumIDs = [.local: MusicLocalAlbum.encode(artist: albumArtist, album: album)] }
        return track
    }

    private func query<T>(_ sql: String, _ bindings: [Database.Value] = [], _ map: (Database.Row) -> T?) -> [T] {
        let rows = (try? database?.read { db in try db.query(sql, bindings) { map($0) } }) ?? nil
        return (rows ?? []).compactMap { $0 }
    }

    /// `%text%` for LIKE, its own `%` and `_` escaped.
    static func pattern(_ text: String) -> Database.Value {
        .text("%" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%")
    }

    public var songCount: Int {
        let count = try? database?.read { db in try db.scalar("SELECT COUNT(*) FROM local_tracks") }
        return (count ?? nil) ?? 0
    }

    /// Every song, by title; or those whose title, artist or album holds `matching`.
    public func songs(matching text: String = "") -> [MusicTrack] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return query("SELECT \(Self.columns) FROM local_tracks ORDER BY title COLLATE NOCASE, path", [], Self.track) }
        let like = Self.pattern(text)
        return query("SELECT \(Self.columns) FROM local_tracks WHERE title LIKE ?1 ESCAPE '\\' OR artist LIKE ?1 ESCAPE '\\' OR album LIKE ?1 ESCAPE '\\' ORDER BY title COLLATE NOCASE, path",
                     [like], Self.track)
    }

    /// Albums (songs that name one), by title.
    public func albums(matching text: String = "") -> [MusicCollection] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = text.isEmpty ? "" : "AND (album LIKE ?1 ESCAPE '\\' OR album_artist LIKE ?1 ESCAPE '\\')"
        return query("""
            SELECT album_artist, album, COUNT(*), MAX(year), MAX(CASE WHEN artwork = 1 THEN id END) FROM local_tracks
            WHERE album != '' \(filter) GROUP BY album_artist, album ORDER BY album COLLATE NOCASE, album_artist COLLATE NOCASE
            """, text.isEmpty ? [] : [Self.pattern(text)]) { row in
            guard let artist = row.string(0), let album = row.string(1) else { return nil }
            return MusicCollection(kind: .album, platform: .local, collectionID: MusicLocalAlbum.encode(artist: artist, album: album), title: album,
                                   subtitle: artist, artwork: row.string(4).flatMap(MusicOwnArtwork.local), trackCount: row.int(2),
                                   year: row.isNull(3) || row.int(3) == 0 ? nil : String(row.int(3)))
        }
    }

    public func artists(matching text: String = "") -> [MusicLocalArtist] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query("""
            SELECT artist, SUM(songs), SUM(CASE WHEN album != '' THEN 1 ELSE 0 END) FROM (
                SELECT artist, album_artist, album, COUNT(*) AS songs FROM local_tracks \(text.isEmpty ? "" : "WHERE artist LIKE ?1 ESCAPE '\\'")
                GROUP BY artist, album_artist, album
            ) GROUP BY artist ORDER BY artist = '', artist COLLATE NOCASE
            """, text.isEmpty ? [] : [Self.pattern(text)]) { row in
            MusicLocalArtist(name: row.string(0) ?? "", songs: row.int(1), albums: row.int(2))
        }
    }

    public func tracks(albumArtist: String, album: String) -> [MusicTrack] {
        query("SELECT \(Self.columns) FROM local_tracks WHERE album_artist = ? AND album = ? ORDER BY disc, track, path",
              [.text(albumArtist), .text(album)], Self.track)
    }

    public func tracks(artist: String) -> [MusicTrack] {
        query("SELECT \(Self.columns) FROM local_tracks WHERE artist = ? ORDER BY album COLLATE NOCASE, disc, track, path", [.text(artist)], Self.track)
    }

    // MARK: Playing

    /// The file of a song in the index, its folder's access started.
    func file(_ id: String) throws -> URL {
        guard let slash = id.firstIndex(of: "/"), let folder = folder(String(id[..<slash])) else { throw MusicProviderError.noResource }
        let root = try url(of: folder)
        return LocalFolders.place(String(id[id.index(after: slash)...]), in: root)
    }

    func selection(for track: MusicTrack, id: String) async throws -> MusicPlaybackSelection {
        let url = try file(id)
        try await Self.download(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw MusicProviderError.noResource }
        var probe = (try? await AVFoundationMusicInspector.inspect(ResolvedMusicStream(url: url)))
            ?? MusicProbeResult(format: MusicAudioFormat(codec: MusicOwnPlayback.codec(suffix: url.pathExtension)), duration: track.duration, evidence: [.header])
        probe.completeness = .complete
        probe.byteLength = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        guard probe.format.codec != .unknown || Self.audioExtensions.contains(url.pathExtension.lowercased()) else {
            throw MusicProviderError.unsupportedFormat(url.pathExtension)
        }
        return MusicOwnPlayback.selection(track, platform: .local, songID: id, provider: .local, url: url, probe: probe)
    }

    /// A file iCloud Drive keeps only in the cloud comes down first: a coordinated read waits for it.
    static func download(_ url: URL) async throws {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus != .current else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        try await Task.detached {
            var failure: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { _ in }
            if let failure { throw failure }
        }.value
    }

    /// An .lrc file beside the song (same name), else lyrics in its tags.
    func lyrics(id: String) async -> MusicLyrics? {
        guard let url = try? file(id) else { return nil }
        let base = url.deletingPathExtension().lastPathComponent
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        if let name = siblings.first(where: { ($0 as NSString).pathExtension.lowercased() == "lrc" && ($0 as NSString).deletingPathExtension == base }),
           let text = Self.text(url.deletingLastPathComponent().appending(component: name)),
           var lyrics = MusicLyrics.parse(text, platform: .local) {
            lyrics.sourceName = name
            return lyrics
        }
        guard let text = await MusicLocalTags.lyrics(url), var lyrics = MusicLyrics.parse(text, platform: .local) else { return nil }
        lyrics.sourceName = url.lastPathComponent
        return lyrics
    }

    /// A text file in UTF-8 or UTF-16 (with its mark), else GB 18030, as Chinese .lrc files often are.
    static func text(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000 else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) { return text }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb)
    }

    /// The cover inside the file, else a cover image in its folder.
    func artworkData(id: String) async -> Data? {
        guard let url = try? file(id) else { return nil }
        if let data = await MusicLocalTags.artwork(url) { return data }
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let image = names.first { name in
            let lower = (name as NSString).deletingPathExtension.lowercased()
            return Self.imageExtensions.contains((name as NSString).pathExtension.lowercased()) && (Self.coverNames.contains(lower) || lower.hasPrefix("albumart"))
        }
        return image.flatMap { try? Data(contentsOf: folder.appending(component: $0)) }
    }
}

/// An album's ID in the local index: its album artist and title.
public enum MusicLocalAlbum {
    public static func encode(artist: String, album: String) -> String { artist + "\u{1F}" + album }
    public static func decode(_ id: String) -> (artist: String, album: String)? {
        let parts = id.components(separatedBy: "\u{1F}")
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

/// The local index's albums for the collection page.
public struct MusicLocalCatalog: MusicCollectionSource {
    public let platform = MusicPlatform.local
    let library: MusicLocalLibrary
    public init(library: MusicLocalLibrary = .shared) { self.library = library }

    public func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        kind == .album && page == 1 ? library.albums(matching: query) : []
    }

    public func tracks(of collection: MusicCollection) async throws -> [MusicTrack] {
        guard let (artist, album) = MusicLocalAlbum.decode(collection.collectionID) else { throw MusicProviderError.noResource }
        return library.tracks(albumArtist: artist, album: album)
    }
}

/// An audio file found under a folder: its path there, size and date.
struct MusicLocalFile: Sendable {
    var path: String
    var size: Int
    var modified: Double
    /// False for a file iCloud Drive keeps only in the cloud: its name is all the index reads, so indexing doesn't
    /// download the whole library.
    var downloaded: Bool
}

/// What the index keeps of a file.
struct MusicLocalEntry: Equatable, Sendable {
    var path: String
    var size: Int
    var modified: Double
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var track: Int?
    var disc: Int?
    var year: Int?
    var duration: Double?
    var codec: String
    var artwork: Bool
    var lyrics: Bool

    func insert(_ db: Database.Connection, folder: String) throws {
        func number(_ value: Int?) -> Database.Value { value.map { .integer(Int64($0)) } ?? .null }
        try db.execute("""
            INSERT OR REPLACE INTO local_tracks(id, folder, path, size, modified, title, artist, album, album_artist, track, disc, year,
                duration, codec, artwork, lyrics) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(folder + "/" + path), .text(folder), .text(path), .init(size), .real(modified), .text(title), .text(artist), .text(album),
                  .text(albumArtist), number(track), number(disc), number(year), duration.map { .real($0) } ?? .null, .text(codec),
                  .init(artwork), .init(lyrics)])
    }
}

/// A file's tags as AVFoundation reads them (ID3, iTunes, Vorbis comments, RIFF/AIFF), and what its name says when it
/// has none.
enum MusicLocalTags {
    enum Field { case title, artist, album, albumArtist, track, disc, year, lyrics, artwork }

    /// The field an item holds, by its common key or by its own key in any format.
    static func field(commonKey: String?, identifier: String?) -> Field? {
        switch commonKey {
        case "title": return .title
        case "artist": return .artist
        case "albumName": return .album
        case "artwork": return .artwork
        default: break
        }
        guard let identifier else { return nil }
        // iTunes keys spell © as "%A9", a Latin-1 byte, which percent-decoding as UTF-8 refuses.
        let raw = (identifier.split(separator: "/", maxSplits: 1).last.map(String.init) ?? identifier).replacingOccurrences(of: "%A9", with: "©", options: .caseInsensitive)
        let key = (raw.removingPercentEncoding ?? raw).lowercased()
        switch key {
        case "tit2", "©nam", "title", "inam": return .title
        case "tpe1", "©art", "artist", "iart": return .artist
        case "talb", "©alb", "album", "iprd": return .album
        case "tpe2", "aart", "albumartist", "album artist", "album_artist": return .albumArtist
        case "trck", "trkn", "tracknumber", "track", "itrk": return .track
        case "tpos", "disk", "discnumber", "disc": return .disc
        case "tyer", "tdrc", "tdor", "©day", "date", "year", "icrd": return .year
        case "uslt", "©lyr", "lyrics", "unsyncedlyrics", "unsynced lyrics": return .lyrics
        case "apic", "covr", "metadata_block_picture", "pic": return .artwork
        default: return nil
        }
    }

    /// The first number in "3/12", "2021-05-01", "03".
    static func number(_ text: String?) -> Int? {
        guard let text, let range = text.range(of: #"\d+"#, options: .regularExpression) else { return nil }
        return Int(text[range]).flatMap { $0 > 0 ? $0 : nil }
    }

    static func read(_ file: MusicLocalFile, root: URL, covers: [String: String]) async -> MusicLocalEntry {
        let url = LocalFolders.place(file.path, in: root)
        let name = (file.path as NSString).lastPathComponent
        let directory = (file.path as NSString).deletingLastPathComponent
        let guess = MusicLocalNames.guess(fileName: name, folder: (directory as NSString).lastPathComponent)
        var entry = MusicLocalEntry(path: file.path, size: file.size, modified: file.modified, title: guess.title, artist: guess.artist ?? "",
                                    album: guess.album ?? "", albumArtist: "", track: guess.track, disc: nil, year: nil, duration: nil,
                                    codec: url.pathExtension.lowercased(), artwork: covers[directory] != nil, lyrics: false)
        if file.downloaded {
            let asset = AVURLAsset(url: url)
            if let items = try? await asset.load(.metadata) {
                var tags: [Field: String] = [:]
                for item in items {
                    guard let field = field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) else { continue }
                    switch field {
                    case .artwork: entry.artwork = true
                    case .lyrics: entry.lyrics = true
                    case .track where tags[.track] == nil:
                        if let data = try? await item.load(.dataValue), data.count >= 4, item.identifier?.rawValue.hasSuffix("trkn") == true {
                            tags[.track] = String(Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3]))
                        } else if let text = try? await item.load(.stringValue) { tags[.track] = text }
                        else if let number = try? await item.load(.numberValue) { tags[.track] = number.stringValue }
                    case .disc where tags[.disc] == nil:
                        if let data = try? await item.load(.dataValue), data.count >= 4, item.identifier?.rawValue.hasSuffix("disk") == true {
                            tags[.disc] = String(Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3]))
                        } else if let text = try? await item.load(.stringValue) { tags[.disc] = text }
                    default:
                        if tags[field] == nil, let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                            tags[field] = text
                        }
                    }
                }
                if let title = tags[.title] { entry.title = title }
                if let artist = tags[.artist] { entry.artist = artist }
                if let album = tags[.album] { entry.album = album }
                entry.albumArtist = tags[.albumArtist] ?? ""
                entry.track = number(tags[.track]) ?? entry.track
                entry.disc = number(tags[.disc])
                entry.year = number(tags[.year]).flatMap { $0 > 1000 ? $0 : nil }
            }
            if let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 { entry.duration = duration.seconds }
        }
        if entry.albumArtist.isEmpty { entry.albumArtist = entry.artist }
        return entry
    }

    static func lyrics(_ url: URL) async -> String? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) == .lyrics {
            if let text = try? await item.load(.stringValue), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    static func artwork(_ url: URL) async -> Data? {
        guard let items = try? await AVURLAsset(url: url).load(.metadata) else { return nil }
        for item in items where field(commonKey: item.commonKey?.rawValue, identifier: item.identifier?.rawValue) == .artwork {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        return nil
    }
}

/// A song's title, artist, album and number from its file name, for files without tags: "03. Title.mp3",
/// "Artist - Title.flac", in a folder named after the album.
enum MusicLocalNames {
    struct Guess: Equatable { var title: String; var artist: String?; var album: String?; var track: Int? }

    private static let numbered = try! NSRegularExpression(pattern: #"^\s*(?:CD\s*\d+\s*[-_.]\s*)?(\d{1,3})(?:\s*[.\-_)、]\s*|\s+)"#, options: .caseInsensitive)

    static func guess(fileName: String, folder: String) -> Guess {
        var name = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        var track: Int?
        let whole = NSRange(name.startIndex..., in: name)
        if let match = numbered.firstMatch(in: name, range: whole), let digits = Range(match.range(at: 1), in: name), let end = Range(match.range, in: name),
           end.upperBound < name.endIndex {
            track = Int(name[digits])
            name = String(name[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        var artist: String?
        let parts = name.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count == 2 { artist = parts[0]; name = parts[1] }
        let album = folder.isEmpty || folder == "." ? nil : folder
        return Guess(title: name.isEmpty ? (fileName as NSString).deletingPathExtension : name, artist: artist, album: album, track: track)
    }
}
