import Foundation
import os

/// A folder on this device in Cloud Files (#2755): one picked in the Files app or Finder, or on iPhone and iPad the
/// app's own Documents folder, which Files shows as On My iPhone › Yingxia. Its videos play where they are, as a
/// downloaded file does: AVPlayer opens them, and `Remux` repackages MKV, AVI, disc images and the like from the file
/// itself. A file opened with the app from Files, the share sheet or Finder is kept the same way, out of the list, so
/// Continue Watching can play it again after a relaunch.
public struct LocalFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Where it was when last opened, shown under its name.
    public var path: String
    /// The system's bookmark for what was picked: the picker's permission ends with the launch, and the bookmark
    /// carries it on. Nil for the app's Documents folder, which needs none.
    public var bookmark: Data?
    /// One file opened with the app, not a folder.
    public var isFile: Bool
    public init(id: String = UUID().uuidString, name: String, path: String, bookmark: Data?, isFile: Bool = false) {
        self.id = id; self.name = name; self.path = path; self.bookmark = bookmark; self.isFile = isFile
    }
}

/// The local folders and opened files, kept on this device only: a bookmark opens nothing anywhere else, so neither
/// iCloud sync nor backups carry them. Apple TV has no files to pick, and keeps none.
public enum LocalFolders {
    static var fileURL: URL { CloudDriveAccounts.folder.appendingPathComponent("local-folders.json") }
    /// The app's own Documents folder.
    public static let documentsID = "documents"
    /// Opened files kept for Continue Watching; the oldest goes first.
    static let openedFileLimit = 50
    private static let saving = NSLock()
    /// Folders and files opened this launch, by id, and whether their access was started. Access lasts until it is
    /// stopped, so it is started once and kept while the folder is in Cloud Files: the player reads a file long after
    /// its folder was listed.
    private static let opened = OSAllocatedUnfairLock(initialState: [String: (url: URL, scoped: Bool)]())

    /// The folders Cloud Files lists: the app's Documents folder on iPhone and iPad, then those added.
    public static func folders() -> [LocalFolder] {
        var folders = load().filter { !$0.isFile }
        #if os(iOS)
        folders.insert(documents, at: 0)
        #endif
        return folders
    }

    /// A folder or opened file by its id.
    public static func folder(id: String) -> LocalFolder? {
        #if os(iOS)
        if id == documentsID { return documents }
        #endif
        return load().first { $0.id == id }
    }

    #if os(iOS)
    /// Files and Finder's file sharing put videos here (UIFileSharingEnabled in project.yml).
    static var documents: LocalFolder {
        LocalFolder(id: documentsID, name: L10n.text("On This Device"), path: URL.documentsDirectory.path, bookmark: nil)
    }
    #endif

    static func load() -> [LocalFolder] { load(from: fileURL) }

    /// The folders saved in `file`; a list this build can't decode is set aside under a `.corrupt-` name,
    /// keeping its security bookmarks for a later build (or the viewer) instead of reading it as empty and
    /// losing it at the next save.
    static func load(from file: URL) -> [LocalFolder] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        guard let saved = try? JSONDecoder().decode([LocalFolder].self, from: data) else {
            DamagedFile.setAside(file)
            Diagnostics.shared.record(.warning, "files", "local-folders.json can't be decoded; set aside")
            return []
        }
        return saved
    }

    private static func save(_ folders: [LocalFolder]) throws { try save(folders, to: fileURL) }

    /// An empty save doesn't replace a damaged list that is still sitting beside `file` as a recovery copy.
    static func save(_ folders: [LocalFolder], to file: URL) throws {
        guard !(folders.isEmpty && DamagedFile.exists(beside: file)) else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(folders).write(to: file, options: .atomic)
        NotificationCenter.default.post(name: CloudFiles.drivesChanged, object: nil)
    }

    /// Adds a folder picked in the system's folder picker; picking a saved one again renews its bookmark.
    @discardableResult
    public static func add(_ url: URL) throws -> LocalFolder { try keep(url, isFile: false) }

    /// Keeps a file opened with the app, so it plays and resumes as a folder's file does.
    public static func opened(_ url: URL) throws -> LocalFolder { try keep(url, isFile: true) }

    /// Whether what was picked is a folder. The picker's address reads only while accessed.
    public static func isFolder(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
    }

    private static func keep(_ url: URL, isFile: Bool) throws -> LocalFolder {
        // The picker's address reads only while accessed, the bookmark included.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try bookmarkData(url)
        let path = url.standardizedFileURL.path
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        var dropped: [String] = []
        let folder: LocalFolder = try saving.withLock {
            var saved = load()
            let folder: LocalFolder
            if let index = saved.firstIndex(where: { $0.isFile == isFile && $0.path == path }) {
                saved[index].bookmark = bookmark
                folder = saved[index]
                // The file opened last is the newest kept.
                if isFile { saved.append(saved.remove(at: index)) }
            } else {
                folder = LocalFolder(name: name, path: path, bookmark: bookmark, isFile: isFile)
                saved.append(folder)
            }
            let files = saved.filter(\.isFile)
            if files.count > openedFileLimit {
                dropped = files.prefix(files.count - openedFileLimit).map(\.id)
                saved.removeAll { dropped.contains($0.id) }
            }
            try save(saved)
            return folder
        }
        // Opened again from the new bookmark next time.
        (dropped + [folder.id]).forEach(release)
        return folder
    }

    public static func remove(_ id: String) throws {
        try saving.withLock { try save(load().filter { $0.id != id }) }
        release(id)
    }

    private static func release(_ id: String) {
        if let open = opened.withLock({ $0.removeValue(forKey: id) }), open.scoped { open.url.stopAccessingSecurityScopedResource() }
    }

    // MARK: Opening

    /// Where the folder (or file) is now, its access started. A bookmark the system calls stale (the folder was moved
    /// or renamed, or its drive attached again) still opens it, and is saved afresh for next time.
    static func url(of folder: LocalFolder) throws -> URL {
        if let open = opened.withLock({ $0[folder.id] }) { return open.url }
        guard let bookmark = folder.bookmark else {
            #if os(iOS)
            return URL.documentsDirectory
            #else
            throw TVError.invalidURL
            #endif
        }
        var stale = false
        let url: URL
        do { url = try resolve(bookmark, stale: &stale) } catch {
            Diagnostics.shared.failure("files", "local bookmark", error)
            throw TVError.unsupported(L10n.text("%@ can't be opened any more. Remove it and add it again.", folder.name))
        }
        let scoped = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? bookmarkData(url) {
            try? saving.withLock {
                var saved = load()
                guard let index = saved.firstIndex(where: { $0.id == folder.id }) else { return }
                saved[index].bookmark = fresh; saved[index].path = url.standardizedFileURL.path
                try save(saved)
            }
        }
        // Another call may have opened it meanwhile: one access is kept.
        let kept = opened.withLock { open -> URL? in
            if let other = open[folder.id] { return other.url }
            open[folder.id] = (url, scoped)
            return nil
        }
        if let kept {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return kept
        }
        return url
    }

    static func bookmarkData(_ url: URL) throws -> Data {
        #if os(macOS)
        // The Mac app isn't sandboxed, where a security-scoped bookmark may be refused; a plain one opens the folder then.
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) { return data }
        #endif
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ bookmark: Data, stale: inout Bool) throws -> URL {
        #if os(macOS)
        if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) { return url }
        #endif
        return try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    // MARK: Browsing and playing

    static func list(_ folder: LocalFolder, path: String) async throws -> [CloudFile] {
        let root = try url(of: folder)
        return try await Task.detached {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            // Before build 101 a picked file could be kept as a folder, which then never opened ("Not a directory").
            if folder.isFile || values.isDirectory == false {
                return [CloudFile(id: "/" + root.lastPathComponent, name: root.lastPathComponent, isFolder: false,
                                  size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate)]
            }
            return try list(root, path: path)
        }.value
    }

    /// The files and folders at `path` under `root`. What Files and Finder hide is left out; a file iCloud Drive keeps
    /// only in the cloud (".Film.mkv.icloud") is listed under its own name, and downloads when it plays.
    static func list(_ root: URL, path: String) throws -> [CloudFile] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        let base = clean(path) == "/" ? "" : clean(path)
        let urls = try FileManager.default.contentsOfDirectory(at: place(path, in: root), includingPropertiesForKeys: Array(keys))
        return urls.compactMap { url in
            var name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: keys)
            if name.hasPrefix(".") {
                guard name.hasSuffix(".icloud"), name.count > 8 else { return nil }
                name = String(name.dropFirst().dropLast(7))
                return CloudFile(id: base + "/" + name, name: name, isFolder: false, modified: values?.contentModificationDate)
            }
            guard values?.isHidden != true else { return nil }
            return CloudFile(id: base + "/" + name, name: name, isFolder: values?.isDirectory == true && values?.isPackage != true,
                             size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate)
        }
    }

    /// A file's address: AVPlayer and `Remux` read it where it is.
    static func stream(_ folder: LocalFolder, path: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        return try await file(folder, path: path)
    }

    /// A file beside a video, such as its subtitles.
    static func source(_ folder: LocalFolder, path: String, name: String) async throws -> CloudStreams.Source {
        let url = try await file(folder, path: path)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return CloudStreams.Source(url: url, headers: [:], length: size, name: name)
    }

    private static func file(_ folder: LocalFolder, path: String) async throws -> URL {
        let root = try url(of: folder)
        let isFile = folder.isFile || (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false
        let url = isFile ? root : place(path, in: root)
        try await download(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw TVError.unsupported(L10n.text("This file no longer exists.")) }
        return url
    }

    /// A file iCloud Drive keeps only in the cloud comes down before it plays. A coordinated read waits for it: read
    /// in place, each range AVPlayer asks for would wait instead.
    private static func download(_ url: URL) async throws {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        // Listed as ".Film.mkv.icloud" where the system still shows such files by that name.
        let placeholder = url.deletingLastPathComponent().appending(component: "." + url.lastPathComponent + ".icloud")
        guard values?.isUbiquitousItem == true && values?.ubiquitousItemDownloadingStatus != .current
                || FileManager.default.fileExists(atPath: placeholder.path) else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        try await Task.detached {
            var failure: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { _ in }
            if let failure { throw failure }
        }.value
    }

    /// "/" or "/a/b", with no "." or "..", so a path never leaves its folder.
    static func clean(_ path: String) -> String {
        "/" + path.split(separator: "/").filter { $0 != "." && $0 != ".." }.joined(separator: "/")
    }

    static func place(_ path: String, in root: URL) -> URL {
        clean(path).split(separator: "/").reduce(root) { $0.appending(component: String($1)) }
    }
}
