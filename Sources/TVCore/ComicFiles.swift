import Foundation
import ImageIO

/// Where a comic's bytes are: a file or folder of a drive in Cloud Files, and the archives inside archives on the way
/// to it. It is the comic's id, its volumes' and its pages', written as short JSON.
public struct ComicLocation: Codable, Hashable, Sendable {
    /// The drive's key in Cloud Files (`CloudFilesDrive.key`).
    public var drive: String
    /// The file's or folder's id on the drive.
    public var id: String
    public var name: String
    /// A folder on the drive rather than an archive.
    public var isFolder: Bool
    /// The paths of the archives inside archives, outermost first.
    public var inner: [String]
    /// The Cloud Files folder the comic was opened in, which offers to continue it. Only on a comic's own location.
    public var parent: String?

    public init(drive: String, id: String, name: String, isFolder: Bool, inner: [String] = [], parent: String? = nil) {
        self.drive = drive; self.id = id; self.name = name; self.isFolder = isFolder; self.inner = inner; self.parent = parent
    }

    enum CodingKeys: String, CodingKey { case drive = "d", id = "i", name = "n", isFolder = "f", inner = "e", parent = "p" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        drive = try container.decode(String.self, forKey: .drive)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        isFolder = try container.decodeIfPresent(Bool.self, forKey: .isFolder) ?? false
        inner = try container.decodeIfPresent([String].self, forKey: .inner) ?? []
        parent = try container.decodeIfPresent(String.self, forKey: .parent)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(drive, forKey: .drive)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if isFolder { try container.encode(true, forKey: .isFolder) }
        if !inner.isEmpty { try container.encode(inner, forKey: .inner) }
        try container.encodeIfPresent(parent, forKey: .parent)
    }

    /// Names the archive or folder for caches: the same wherever it was opened from.
    var key: String { ([drive, id] + inner).joined(separator: "\n") }
    /// The archive inside this one at `path`.
    func entering(_ path: String) -> ComicLocation { ComicLocation(drive: drive, id: id, name: name, isFolder: false, inner: inner + [path]) }
    /// The archive's or folder's own name.
    var ownName: String { inner.last.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? name }
    /// This location as a comic's id (`ComicFiles.token`).
    var token: String { ComicFiles.token(self) }
    /// The `tvbox-files:` address of the drive's file.
    var fileURL: URL {
        var address = URLComponents()
        address.scheme = CloudFiles.scheme; address.host = "file"
        address.queryItems = [URLQueryItem(name: "drive", value: drive), URLQueryItem(name: "id", value: id), URLQueryItem(name: "name", value: name)]
        return address.url!
    }
}

/// Comics read straight from Cloud Files (流式阅读): a ZIP, CBZ, RAR, CBR, 7z or CB7 archive opens from its table of
/// contents and reads page by page from the drive, NAS or device, never downloaded or unpacked whole; a folder of
/// pictures reads as they are. Folders and archives nest freely, a folder of archives, an archive of folders and
/// further archives, and each folder of pictures or archive inside becomes a volume (a chapter to the reader).
///
/// They read in the Manga section's reader as comics of a source of their own (`sourceKey`), which `MangaRuntime` and
/// `MangaImages` hand over to here: a comic's id is its `ComicLocation`, a chapter's its volume, a page's the archive
/// and the entry. Progress and Continue Reading are the Manga section's.
public enum ComicFiles {
    public static let sourceKey = "builtin.comicfiles"
    public static func handles(_ source: String) -> Bool { source == sourceKey }
    /// Folders looked into for volumes when a folder opens, at most, and how deep. The folder count is bounded so
    /// opening a whole library as one comic can't list without end, but high enough for a long series whose chapters
    /// are folders: at 80, every chapter past the 79th silently never existed.
    static let folderLimit = 1000, depthLimit = 4
    /// The most one page may weigh, however it is read — an archive entry, a picture file of a folder, or a page
    /// checked before an installed copy is replaced. Past it the page is refused (`pageTooLarge`) instead of being
    /// held whole in memory: a crafted archive could otherwise name a page of hundreds of megabytes.
    static let pageLimit: Int64 = 64 << 20

    // MARK: Comics

    /// An archive in a Cloud Files folder, as a comic.
    public static func comic(archive file: CloudFile, in drive: CloudFilesDrive, folder: String) -> MangaComic {
        comic(ComicLocation(drive: drive.key, id: file.id, name: file.name, isFolder: false, parent: folder), drive: drive)
    }

    /// A Cloud Files folder holding pictures, or archives, as a comic.
    public static func comic(folder id: String, name: String, in drive: CloudFilesDrive, parent: String?) -> MangaComic {
        comic(ComicLocation(drive: drive.key, id: id, name: name, isFolder: true, parent: parent), drive: drive)
    }

    private static func comic(_ location: ComicLocation, drive: CloudFilesDrive?, sourceKey: String = sourceKey) -> MangaComic {
        MangaComic(id: token(location), sourceKey: sourceKey, title: location.isFolder ? location.name : ComicNames.title(location.name),
                   subtitle: drive?.name ?? "")
    }

    /// Where an installed comic file (`kind: "file"`) is: its source key is its drive, so
    /// its volumes, chapters and pages are this reader's, under its own source.
    static func fileLocation(_ source: MangaInstalledSource) -> ComicLocation {
        let ext = (source.key as NSString).pathExtension
        return ComicLocation(drive: source.key, id: source.key,
                             name: ext.isEmpty ? source.name : source.name + "." + ext, isFolder: false)
    }

    /// An installed comic file as its source's one comic, its first page as its cover.
    static func fileComic(_ source: MangaInstalledSource) async throws -> MangaComic {
        try await details(token(fileLocation(source)), sourceKey: source.key).comic
    }

    /// Whether a comic file on this device opens and a page of it decodes, checked on the file
    /// itself: its table of contents is read fresh (`ComicCache.freshIndex`), under a name no
    /// cache knows, so neither the kept copy's cached index, its open archive nor its memoised
    /// volumes and pages can pass a replacement that is damaged, passworded or picture-less.
    /// A comic whose pictures are all in an archive inside it is checked through that archive.
    /// The page read is bounded (`pageLimit`, `verifyPixelLimit`) and decoded as a small
    /// thumbnail, so a text file named `001.jpg` does not pass and a huge page is never held
    /// whole just to prove the archive opens; a page past the bound is skipped for the next.
    static func verifyReadable(_ file: URL, name: String) async throws {
        try await verify(bytes: LocalFileBytes(file), name: name, depth: 0)
    }

    private static func verify(bytes: any RandomAccessBytes, name: String, depth: Int) async throws {
        let index = try await ComicCache.freshIndex(bytes)
        let stamp = UUID().uuidString
        let location = ComicLocation(drive: "verify." + stamp, id: stamp, name: name, isFolder: false)
        let archive = OpenComicArchive(location: location, bytes: bytes, index: index)
        // A solid archive unpacks into the cache to read a page; that copy is this check's alone.
        defer { try? FileManager.default.removeItem(at: ComicCache.folder("Unpacked", location.key + "|\(bytes.size)")) }
        let images = index.entries.map(\.path).filter { ComicNames.isImage($0) && !ComicNames.hidden($0) }
        let ordered = ComicNames.ext(name) == "epub" ? await epubPages(archive, images: images) : ComicNames.sorted(images)
        guard !ordered.isEmpty else {
            guard depth < depthLimit else { throw ComicArchiveError.noImages }
            for entry in index.entries where ComicNames.isArchive(entry.path) && !ComicNames.hidden(entry.path) && !entry.encrypted {
                let key = "verify." + stamp + "|" + entry.path
                defer { try? FileManager.default.removeItem(at: ComicCache.folder("Nested", key + "|\(bytes.size)")) }
                if (try? await verify(bytes: archive.nested(entry.path, key: key), name: entry.name, depth: depth + 1)) != nil { return }
            }
            throw ComicArchiveError.noImages
        }
        let sizes = Dictionary(index.entries.map { ($0.path, $0.size) }, uniquingKeysWith: { first, _ in first })
        var failure: Error = ComicArchiveError.noImages, tried = 0
        for path in ordered {
            // Past the bound a page is not read at all: the next one may prove the archive.
            guard let size = sizes[path], size > 0, size <= pageLimit else {
                failure = (sizes[path] ?? 0) > pageLimit ? ComicArchiveError.pageTooLarge : ComicArchiveError.damaged
                continue
            }
            guard tried < 8 else { break }
            tried += 1
            do {
                let data = try await archive.data(path)
                guard data.count <= pageLimit, decodesThumbnail(data) else { throw ComicArchiveError.damaged }
                return
            } catch { failure = error }
        }
        throw failure
    }

    /// The most pixels a page checked before replacing a kept copy may hold: enough for any
    /// ordinary scan, far from decoding a crafted archive's page whole.
    private static let verifyPixelLimit: Double = 100_000_000

    /// Whether these bytes are a picture this device can decode, proved by decoding a
    /// thumbnail of at most 64 pixels: plain text named as a page fails here.
    private static func decodesThumbnail(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return false }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0, width * height <= verifyPixelLimit else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) != nil
    }

    /// The cache folders one copy of an installed comic file derives: its cached index, a
    /// solid or 7-Zip copy unpacked whole, and every archive inside it (its nested copy, its
    /// own index and unpacking, and so on down). They are keyed by location and size, so a
    /// replacement of the same size would otherwise be read through the old copy's folders;
    /// collecting them from a copy before it goes, and from its replacement, names every
    /// folder either copy could be read through. Reading an inner archive's index may unpack
    /// it into its nested folder first; that folder is in the list and goes with the rest.
    static func derivedCacheFolders(_ location: ComicLocation, file: URL) async -> [URL] {
        guard let bytes = try? LocalFileBytes(file) else { return [] }
        var folders: [URL] = [], budget = 200
        func walk(_ location: ComicLocation, _ bytes: any RandomAccessBytes, depth: Int) async {
            folders.append(ComicCache.folder("Index", location.key + "|\(bytes.size)").appendingPathExtension("json"))
            folders.append(ComicCache.folder("Unpacked", location.key + "|\(bytes.size)"))
            guard depth < depthLimit, let index = try? await ComicCache.freshIndex(bytes) else { return }
            let archive = OpenComicArchive(location: location, bytes: bytes, index: index)
            for entry in index.entries where ComicNames.isArchive(entry.path) && !ComicNames.hidden(entry.path) && !entry.encrypted {
                guard budget > 0 else { return }
                budget -= 1
                let inner = location.entering(entry.path)
                folders.append(ComicCache.folder("Nested", inner.key + "|\(bytes.size)"))
                // A packed one is unpacked by reading it: with no copy of it here, nothing was read from inside it either.
                guard entry.isStored || FileManager.default.fileExists(atPath: ComicCache.folder("Nested", inner.key + "|\(bytes.size)").path) else { continue }
                if let nested = try? await archive.nested(entry.path, key: inner.key) {
                    await walk(inner, nested, depth: depth + 1)
                }
            }
        }
        await walk(location, bytes, depth: 0)
        return folders
    }

    /// Forgets everything read from an installed comic file's old copy, after its replacement:
    /// the open archive, the memoised volumes and pages, the cached index at either size, and
    /// the nested and unpacked folders either copy derives (`derivedCacheFolders`), which a
    /// same-size replacement would otherwise inherit.
    static func forgetFileCaches(_ source: MangaInstalledSource, sizes: [Int64], folders: [URL] = []) async {
        let location = fileLocation(source)
        await ComicArchives.shared.forget(location)
        await ComicMemo.shared.reset()
        ComicCache.forgetIndex(location, sizes: sizes)
        for size in Set(sizes) {
            try? FileManager.default.removeItem(at: ComicCache.folder("Unpacked", location.key + "|\(size)"))
        }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    /// Where a comic of Cloud Files is; nil for any other comic.
    public static func location(of comic: MangaComic) -> ComicLocation? {
        handles(comic.sourceKey) ? decode(ComicLocation.self, comic.id) : nil
    }

    /// A comic's cover as it was last found: the first page's address, and the
    /// archive or folder it was found in as the drive then described it, so a
    /// file replaced under the same id is not covered by the old one's page.
    private struct KeptCover: Codable {
        var cover: String
        var size: Int64
        var modified: Double?
    }

    private static func keptCoverFile(_ location: ComicLocation) -> URL {
        ComicCache.folder("Covers", location.key).appendingPathComponent("cover.json")
    }

    private static func keptRecord(_ location: ComicLocation) -> KeptCover? {
        guard let data = try? Data(contentsOf: keptCoverFile(location)) else { return nil }
        return try? JSONDecoder().decode(KeptCover.self, from: data)
    }

    /// The cover kept from the last time this comic's details were read, if the
    /// drive still describes the file as it did then. A library card asks this
    /// before opening anything: the cover's bytes are already in the pictures
    /// cache under this address, so a hit shows the cover with no listing, no
    /// archive opened and no link asked of the drive — on 115, where listings
    /// are paced and links are few at a time, that was the whole wait, every
    /// time the library reopened past the ten minutes volumes are remembered.
    /// Size and date must match exactly: an unknown on either side (a record
    /// kept by details, which knows neither, or a listing that reports
    /// neither) is not a match for a known one, or a file replaced under the
    /// same id would keep the old cover for good — the card returns on a hit
    /// and never looks again. A miss only costs the old lookup, after which
    /// the card keeps the cover again with the file as now described.
    public static func keptCover(of comic: MangaComic, size: Int64, modified: Date?) -> String? {
        guard let location = location(of: comic),
              let kept = keptRecord(location),
              !kept.cover.isEmpty,
              kept.size == size,
              kept.modified == modified?.timeIntervalSince1970
        else { return nil }
        return kept.cover
    }

    /// Keeps a cover a card has just found, with the file as the drive describes
    /// it now, for the next time the library opens.
    public static func keepCover(_ cover: String, of comic: MangaComic, size: Int64, modified: Date?) {
        guard !cover.isEmpty, let location = location(of: comic) else { return }
        let file = keptCoverFile(location)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(KeptCover(cover: cover, size: size, modified: modified?.timeIntervalSince1970)) {
            try? data.write(to: file, options: .atomic)
        }
    }

    /// The comic's volumes as chapters (none when it is one volume), and its first page as its cover.
    /// `fresh` (the page's Refresh) asks the drive again instead of taking the volumes and pages
    /// remembered for ten minutes, so pictures or chapters added on the drive show at once (#11626).
    static func details(_ id: String, sourceKey: String = sourceKey, fresh: Bool = false) async throws -> MangaDetails {
        guard let location = decode(ComicLocation.self, id) else { throw TVError.invalidURL }
        let found = try await volumes(location, fresh: fresh)
        guard let first = found.first else { throw ComicArchiveError.noImages }
        var comic = comic(location, drive: CloudFiles.drive(key: location.drive), sourceKey: sourceKey)
        comic.id = id
        comic.cover = (try? await pages(first.volume, fresh: fresh).first) ?? ""
        // Kept for the library's cards, which otherwise reopen the archive or
        // relist the folder just to learn this address again. The file's size
        // and date aren't known here, so a record a card kept with them stands
        // while the cover is the same one; a different cover is kept without
        // them, and the next card to ask misses once and keeps it with them.
        if comic.cover.isEmpty {
            try? FileManager.default.removeItem(at: keptCoverFile(location))
        } else if keptRecord(location)?.cover != comic.cover {
            keepCover(comic.cover, of: comic, size: 0, modified: nil)
        }
        let chapters = found.count == 1 ? [] : found.map { MangaChapter(id: token($0.volume), title: $0.title) }
        return MangaDetails(files: comic, chapters: chapters)
    }

    /// A volume's pages: the chapter's, or the only volume's. `fresh` lists the drive's folder
    /// (or reopens the archive) again instead of taking the remembered page list.
    static func pages(comic id: String, chapter: String?, fresh: Bool = false) async throws -> [String] {
        if let chapter, let volume = decode(ComicVolume.self, chapter) { return try await pages(volume, fresh: fresh) }
        guard let location = decode(ComicLocation.self, id) else { throw TVError.invalidURL }
        guard let first = try await volumes(location, fresh: fresh).first else { throw ComicArchiveError.noImages }
        return try await pages(first.volume, fresh: fresh)
    }

    /// Where a picture in a comic's own folder reads from: the folder's volume (0 when the comic is one volume) and the
    /// picture's page in it.
    public static func start(at file: CloudFile, in details: MangaDetails) async -> (chapter: Int, page: Int)? {
        guard let root = location(of: details.comic), root.isFolder else { return nil }
        let chapter = details.chapters.firstIndex { decode(ComicVolume.self, $0.id).map { $0.location.isFolder && $0.location.id == root.id } ?? false }
        guard details.chapters.isEmpty || chapter != nil,
              let pages = try? await pages(comic: details.comic.id, chapter: chapter.map { details.chapters[$0].id }),
              let page = pages.firstIndex(where: { decode(ComicPage.self, $0)?.location.id == file.id }) else { return nil }
        return (chapter ?? 0, page)
    }

    // MARK: Volumes

    /// A volume: the pictures of one folder inside an archive (`folder`, "" for its top), every picture of an
    /// archive (`folder` nil), or the pictures of a drive's folder.
    struct ComicVolume: Codable, Hashable, Sendable {
        var location: ComicLocation
        var folder: String?
        enum CodingKeys: String, CodingKey { case location = "l", folder = "f" }
    }

    /// A page: an entry of an archive, or a picture file on a drive (`entry` nil).
    struct ComicPage: Codable, Hashable, Sendable {
        var location: ComicLocation
        var entry: String?
        enum CodingKeys: String, CodingKey { case location = "l", entry = "e" }
    }

    /// The volumes of a comic, in reading order, each titled by the folders and archives it is in, less what they all
    /// share ("Vol 1", not "One Piece / Vol 1").
    static func volumes(_ location: ComicLocation, fresh: Bool = false) async throws -> [(volume: ComicVolume, title: String)] {
        if !fresh, let kept = await ComicMemo.shared.volumes(location.key) { return kept }
        var found: [(volume: ComicVolume, path: [String])] = []
        var complete = true
        if location.isFolder && location.inner.isEmpty {
            var budget = folderLimit
            try await walk(folder: location, path: [], depth: 0, budget: &budget, complete: &complete, into: &found)
            if !complete { Diagnostics.shared.record(.warning, "comics", "folder read in part: volumes=\(found.count)") }
        } else {
            try await walk(archive: location, path: [], depth: 0, fresh: fresh, into: &found)
        }
        // What every volume's path starts with, keeping at least one part of the shortest.
        var shared = found.first?.path ?? []
        for item in found.dropFirst() { shared = Array(zip(shared, item.path).prefix { $0 == $1 }.map(\.0)) }
        let cut = found.count > 1 ? min(shared.count, max(0, (found.map(\.path.count).min() ?? 1) - 1)) : 0
        let rootTitle = location.isFolder ? location.name : ComicNames.title(location.name)
        let titled = found.map { item in
            let parts = Array(item.path.dropFirst(cut))
            return (volume: item.volume, title: parts.isEmpty ? rootTitle : parts.joined(separator: " / "))
        }
        if complete { await ComicMemo.shared.keep(volumes: titled, for: location.key) }
        return titled
    }

    /// An archive's volumes: each folder of pictures in it, and each archive in it, those stored as they are opened
    /// and walked in place, compressed ones a volume each, unpacked only when read.
    private static func walk(archive location: ComicLocation, path: [String], depth: Int, fresh: Bool = false,
                             into found: inout [(volume: ComicVolume, path: [String])]) async throws {
        let archive = try await ComicArchives.shared.archive(location, fresh: fresh)
        // An EPUB is one book however its pictures are foldered inside: one volume, its
        // pages in the book's own order (`epubPages`), not a chapter per folder.
        if ComicNames.ext(location.ownName) == "epub" {
            found.append((ComicVolume(location: location, folder: nil), path))
            return
        }
        let entries = archive.index.entries.filter { !ComicNames.hidden($0.path) }
        enum Item { case folder(String), archive(ComicArchiveEntry) }
        var items: [(key: String, item: Item)] = []
        for folder in Set(entries.filter { ComicNames.isImage($0.path) }.map { directory($0.path) }) { items.append((folder, .folder(folder))) }
        for entry in entries where ComicNames.isArchive(entry.path) { items.append((entry.path, .archive(entry))) }
        // A folder's own pictures before its subfolders: "" and "a" sort before "a/b".
        items.sort { ComicNames.precedes($0.key, $1.key) }
        for (_, item) in items {
            switch item {
            case .folder(let folder):
                let parts = extend(path, folder.split(separator: "/").map(String.init))
                found.append((ComicVolume(location: location, folder: folder), parts))
            case .archive(let entry):
                let parts = extend(path, directory(entry.path).split(separator: "/").map(String.init) + [ComicNames.title(entry.name)])
                let inner = location.entering(entry.path)
                if entry.isStored, depth + 1 < depthLimit, archive.index.format != .sevenZip {
                    do { try await walk(archive: inner, path: parts, depth: depth + 1, fresh: fresh, into: &found); continue } catch {
                        Diagnostics.shared.record(.warning, "comics", "nested archive skipped: \(error.localizedDescription)")
                    }
                }
                if !entry.encrypted { found.append((ComicVolume(location: inner, folder: nil), parts)) }
            }
        }
    }

    /// A drive folder's volumes: its own pictures, then its subfolders' and archives' in name order.
    private static func walk(folder location: ComicLocation, path: [String], depth: Int, budget: inout Int, complete: inout Bool,
                             into found: inout [(volume: ComicVolume, path: [String])]) async throws {
        guard let drive = CloudFiles.drive(key: location.drive) else { throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files.")) }
        budget -= 1
        let files = try await CloudFiles.list(drive, folder: location.id).sorted { ComicNames.precedes($0.name, $1.name) }
        if files.contains(where: { !$0.isFolder && ComicNames.isImage($0.name) }) {
            found.append((ComicVolume(location: location, folder: nil), path))
        }
        for file in files {
            if file.isFolder, depth + 1 < depthLimit {
                // Past the limit, or a subfolder that won't list: what can be read is shown, but the list isn't kept
                // as if it were whole, so opening the comic again looks for the rest.
                guard budget > 0 else { complete = false; continue }
                let inner = ComicLocation(drive: location.drive, id: file.id, name: file.name, isFolder: true)
                do {
                    try await walk(folder: inner, path: path + [file.name], depth: depth + 1, budget: &budget, complete: &complete, into: &found)
                } catch {
                    try Task.checkCancellation()
                    complete = false
                    Diagnostics.shared.record(.warning, "comics", "subfolder skipped: \(error.localizedDescription)")
                }
            } else if !file.isFolder, ComicNames.isArchive(file.name) {
                let archive = ComicLocation(drive: location.drive, id: file.id, name: file.name, isFolder: false)
                found.append((ComicVolume(location: archive, folder: nil), path + [ComicNames.title(file.name)]))
            }
        }
    }

    /// A volume's path with more parts, less a part that repeats the one before: an archive "Vol 1.cbz" often holds
    /// a folder "Vol 1", which says nothing new.
    static func extend(_ path: [String], _ parts: [String]) -> [String] {
        var result = path
        for part in parts where result.last != part { result.append(part) }
        return result
    }

    static func directory(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    // MARK: Pages

    static func pages(_ volume: ComicVolume, fresh: Bool = false) async throws -> [String] {
        let key = token(volume)
        if !fresh, let kept = await ComicMemo.shared.pages(key) { return kept }
        let pages: [String]
        if volume.location.isFolder && volume.location.inner.isEmpty {
            guard let drive = CloudFiles.drive(key: volume.location.drive) else { throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files.")) }
            let files = try await CloudFiles.list(drive, folder: volume.location.id).filter { !$0.isFolder && ComicNames.isImage($0.name) }
            pages = files.sorted { ComicNames.precedes($0.name, $1.name) }.map { file in
                token(ComicPage(location: ComicLocation(drive: volume.location.drive, id: file.id, name: file.name, isFolder: false), entry: nil))
            }
        } else {
            let archive = try await ComicArchives.shared.archive(volume.location, fresh: fresh)
            let paths = archive.index.entries.map(\.path).filter { path in
                ComicNames.isImage(path) && !ComicNames.hidden(path) && (volume.folder == nil || directory(path) == volume.folder)
            }
            let ordered = ComicNames.ext(volume.location.ownName) == "epub"
                ? await epubPages(archive, images: paths) : ComicNames.sorted(paths)
            pages = ordered.map { token(ComicPage(location: volume.location, entry: $0)) }
        }
        guard !pages.isEmpty else { throw ComicArchiveError.noImages }
        await ComicMemo.shared.keep(pages: pages, for: key)
        return pages
    }

    /// An EPUB's pictures in reading order: the spine's order, a fixed-layout page's
    /// picture where the spine names the page, the picture itself where it names one
    /// directly. Pictures the spine never reaches (a cover kept apart, say) go first when
    /// they are named as one, else last; a book whose spine can't be read falls back to
    /// name order, as a ZIP's pages read.
    static func epubPages(_ archive: OpenComicArchive, images: [String]) async -> [String] {
        let byPath = Dictionary(images.map { ($0, $0) }, uniquingKeysWith: { first, _ in first })
        func text(_ path: String) async -> String? {
            // The book's own pages and contents, never a picture in disguise: bounded, so a
            // crafted EPUB cannot make the check (or the shelf) hold one entry whole.
            guard let entry = try? archive.entry(path), entry.size <= 4 << 20,
                  let data = try? await archive.data(path), data.count <= 4 << 20 else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        func attribute(_ name: String, in tag: String) -> String? {
            guard let range = tag.range(of: name + "=\"") ?? tag.range(of: name + "='") else { return nil }
            let rest = tag[range.upperBound...]
            guard let end = rest.firstIndex(of: tag[tag.index(before: range.upperBound)]) else { return nil }
            return String(rest[..<end])
        }
        func tags(_ name: String, in xml: String) -> [String] {
            xml.components(separatedBy: "<" + name).dropFirst().map { String($0.prefix { $0 != ">" }) }
        }
        func resolve(_ href: String, from folder: String) -> String {
            var parts = folder.isEmpty ? [] : folder.split(separator: "/").map(String.init)
            for part in href.removingPercentEncoding?.split(separator: "/") ?? href.split(separator: "/") {
                if part == ".." { if !parts.isEmpty { parts.removeLast() } }
                else if part != "." { parts.append(String(part)) }
            }
            return parts.joined(separator: "/")
        }
        guard let container = await text("META-INF/container.xml"),
              let opf = tags("rootfile", in: container).compactMap({ attribute("full-path", in: $0) }).first,
              let book = await text(opf) else { return ComicNames.sorted(images) }
        let folder = directory(opf)
        var items: [String: String] = [:]
        for item in tags("item", in: book) {
            if let id = attribute("id", in: item), let href = attribute("href", in: item) {
                items[id] = resolve(href, from: folder)
            }
        }
        var ordered: [String] = []
        for reference in tags("itemref", in: book) {
            guard let id = attribute("idref", in: reference), let path = items[id] else { continue }
            if byPath[path] != nil {
                if !ordered.contains(path) { ordered.append(path) }
            } else if let page = await text(path) {
                // A spine page naming its picture, as fixed-layout books lay one out.
                for tag in tags("img", in: page) + tags("image", in: page) {
                    guard let source = attribute("src", in: tag) ?? attribute("xlink:href", in: tag) ?? attribute("href", in: tag) else { continue }
                    let picture = resolve(source, from: directory(path))
                    if byPath[picture] != nil, !ordered.contains(picture) { ordered.append(picture) }
                }
            }
        }
        guard !ordered.isEmpty else { return ComicNames.sorted(images) }
        let rest = ComicNames.sorted(images.filter { !ordered.contains($0) })
        let covers = rest.filter { $0.lowercased().contains("cover") }
        return covers + ordered + rest.filter { !covers.contains($0) }
    }

    /// A page's bytes, never past `pageLimit`: each way of reading one checks before it reads, and this
    /// last check catches a size that was only known once the bytes arrived.
    static func data(_ page: String) async throws -> Data {
        guard let page = decode(ComicPage.self, page) else { throw TVError.invalidURL }
        let data: Data
        if let entry = page.entry {
            data = try await ComicArchives.shared.archive(page.location).data(entry)
        } else {
            data = try await whole(page.location)
        }
        guard Int64(data.count) <= pageLimit else { throw ComicArchiveError.pageTooLarge }
        return data
    }

    /// Whether a page is read from this device, and so isn't worth keeping in the pictures cache.
    static func isLocal(_ page: String) -> Bool {
        let drive = decode(ComicPage.self, page)?.location.drive ?? ""
        return drive.hasPrefix("local.") || drive.hasPrefix("file.")
    }

    // MARK: Reading the drive

    /// A drive's file to read by range: through a block cache from a link or an SMB share, straight from a file here.
    static func bytes(_ location: ComicLocation) async throws -> any RandomAccessBytes {
        // An installed comic file's kept copy, fetched again from its address when this
        // device has none (`MangaSources.fetchedFile`).
        if location.drive.hasPrefix("file.") {
            return try LocalFileBytes(try await MangaSources.shared.fetchedFile(location.drive))
        }
        guard let drive = CloudFiles.drive(key: location.drive) else { throw TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files.")) }
        let url = location.fileURL
        let source = try await CloudFiles.source(url)
        if source.url.isFileURL { return try LocalFileBytes(source.url) }
        if case .alist(let server) = drive, server.isSMB {
            let path = AListServer.folder(location.id)
            return CachedBytes(size: Int64(source.length)) { offset, count in
                var output = Data()
                while output.count < count {
                    let piece = try await SMB.shared.read(server, path: path, offset: offset + Int64(output.count), length: min(1 << 20, count - output.count))
                    if piece.isEmpty { break }
                    output.append(piece)
                }
                return output
            }
        }
        let link = RangedLink(source) { try await CloudFiles.source(url) }
        return CachedBytes(size: try await link.length()) { try await link.read($0, $1) }
    }

    /// A picture file of a drive's folder, whole, and never past `pageLimit`.
    private static func whole(_ location: ComicLocation) async throws -> Data {
        let url = location.fileURL
        let source = try await CloudFiles.source(url)
        if source.url.isFileURL {
            let bytes = try LocalFileBytes(source.url)
            guard bytes.size <= pageLimit else { throw ComicArchiveError.pageTooLarge }
            return try await bytes.read(exactly: Int(bytes.size), at: 0)
        }
        if case .alist(let server) = CloudFiles.drive(key: location.drive), server.isSMB {
            let bytes = try await bytes(location)
            guard bytes.size <= pageLimit else { throw ComicArchiveError.pageTooLarge }
            return try await bytes.read(exactly: Int(bytes.size), at: 0)
        }
        do { return try await RangedLink(source) { try await CloudFiles.source(url) }.whole(limit: pageLimit) } catch TVError.http(403) {
            guard case .baidu = CloudFiles.drive(key: location.drive),
                  let shown = try? await BaiduFiles.shared.picture(location.id, name: location.name) else { throw TVError.http(403) }
            Diagnostics.shared.record(.info, "comics", "baidu refused the original; reading its preview")
            return try await RangedLink(shown) { shown }.whole(limit: pageLimit)
        }
    }

    // MARK: Tokens

    static func token<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func decode<T: Decodable>(_ type: T.Type, _ token: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(token.utf8))
    }
}

extension MangaDetails {
    /// A comic of Cloud Files: its volumes as one untitled group of chapters.
    init(files comic: MangaComic, chapters: [MangaChapter]) {
        self.comic = comic
        tags = []
        groups = chapters.isEmpty ? [] : [MangaChapterGroup(title: "", chapters: chapters)]
        thumbnails = []; recommend = []
        updateTime = ""; uploader = ""; url = ""
        maxPage = nil; subId = nil; isFavorite = nil
    }

}

/// Volume and page lists for ten minutes: the reader asks for them chapter by chapter, and the detail page again.
actor ComicMemo {
    static let shared = ComicMemo()
    private var volumes: [String: (date: Date, value: [(volume: ComicFiles.ComicVolume, title: String)])] = [:]
    private var pages: [String: (date: Date, value: [String])] = [:]

    func volumes(_ key: String) -> [(volume: ComicFiles.ComicVolume, title: String)]? {
        volumes[key].flatMap { Date().timeIntervalSince($0.date) < 600 ? $0.value : nil }
    }
    func keep(volumes value: [(volume: ComicFiles.ComicVolume, title: String)], for key: String) {
        if volumes.count > 40 { volumes = [:] }
        volumes[key] = (Date(), value)
    }
    func pages(_ key: String) -> [String]? { pages[key].flatMap { Date().timeIntervalSince($0.date) < 600 ? $0.value : nil } }
    func keep(pages value: [String], for key: String) {
        if pages.count > 200 { pages = [:] }
        pages[key] = (Date(), value)
    }
    func reset() { volumes = [:]; pages = [:] }
}
