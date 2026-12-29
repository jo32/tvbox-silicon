import Foundation

/// Badge packs downloaded whole to this device (#6240): the pack's file and every picture in it, in a folder per pack.
/// Unlike `BadgePictures`' cache these stay until the viewer removes them, and aren't pruned to the most recent few.
public enum BadgePackDownloads {
    /// Packs of about 700 badges are known; this bounds a runaway one.
    static let most = 1500
    static let budget = 200 * 1024 * 1024

    public struct Status: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public var complete: Bool { done >= total }
        public init(done: Int, total: Int) { self.done = done; self.total = total }
    }

    static var directory: URL {
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        return base.appendingPathComponent("com.tvbox.yingxia/BadgePackDownloads", isDirectory: true)
    }

    static func folder(_ pack: URL, in root: URL) -> URL {
        root.appendingPathComponent(BadgePacks.file(for: pack).deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    private static func folders(in root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    }

    static func packData(_ pack: URL, in root: URL = directory) -> Data? {
        try? Data(contentsOf: folder(pack, in: root).appendingPathComponent("pack.json"))
    }

    static func picture(_ url: URL, in root: URL = directory) -> Data? {
        for folder in folders(in: root) {
            if let data = try? Data(contentsOf: BadgePictures.file(for: url, in: folder)), !data.isEmpty { return data }
        }
        return nil
    }

    static func forget(_ url: URL, in root: URL = directory) {
        for folder in folders(in: root) { BadgePictures.forget(url, in: folder) }
    }

    static func update(_ pack: URL, data: Data, in root: URL = directory) {
        let file = folder(pack, in: root).appendingPathComponent("pack.json")
        if FileManager.default.fileExists(atPath: file.path) { try? data.write(to: file, options: .atomic) }
    }

    /// How many of the pack's pictures are here; nil when the pack wasn't downloaded.
    public static func status(_ pack: URL) async -> Status? {
        await Task.detached(priority: .utility) { status(pack, in: directory) }.value
    }

    static func status(_ pack: URL, in root: URL) -> Status? {
        guard let data = packData(pack, in: root), let read = try? BadgePack(data: data) else { return nil }
        let folder = folder(pack, in: root)
        let pictures = Array(read.pictures.prefix(most))
        return Status(done: pictures.filter { FileManager.default.fileExists(atPath: BadgePictures.file(for: $0, in: folder).path) }.count, total: pictures.count)
    }

    /// Downloads the pack and its pictures, fetching only those missing unless `fresh`. Nil when the pack can't be read.
    public static func download(_ pack: URL, fresh: Bool = false, progress: @escaping @MainActor @Sendable (Status) -> Void) async -> Status? {
        let known = await BadgePacks.shared.saved(pack) != nil
        if fresh || !known { await BadgePacks.shared.refresh(pack) }
        guard let data = (try? Data(contentsOf: BadgePacks.file(for: pack))) ?? packData(pack) else { return nil }
        return await download(data, of: pack, in: directory, fresh: fresh, fetch: { url async in
            if fresh { return await BadgeDownload.data(url) }
            return await BadgePictures.uncached(url)
        }, progress: progress)
    }

    static func download(_ data: Data, of pack: URL, in root: URL, fresh: Bool,
                         fetch: @escaping @Sendable (URL) async -> Data?,
                         progress: @escaping @MainActor @Sendable (Status) -> Void) async -> Status? {
        guard let read = try? BadgePack(data: data), read.count > 0 else { return nil }
        let manager = FileManager.default
        let folder = folder(pack, in: root)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Downloaded again when needed, as the app's other offline copies are.
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
        guard (try? data.write(to: folder.appendingPathComponent("pack.json"), options: .atomic)) != nil else { return nil }

        let pictures = Array(read.pictures.prefix(most))
        let here = { (url: URL) in manager.fileExists(atPath: BadgePictures.file(for: url, in: folder).path) }
        var queue = pictures.filter { fresh || !here($0) }[...]
        var done = pictures.count - queue.count, bytes = 0
        await progress(Status(done: done, total: pictures.count))
        await withTaskGroup(of: (URL, Data?).self) { group in
            func next() {
                guard !Task.isCancelled, let url = queue.popFirst() else { return }
                group.addTask { (url, await fetch(url)) }
            }
            for _ in 0..<6 { next() }
            while let (url, body) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if let body, !body.isEmpty, body.count <= BadgePictures.largest, bytes + body.count <= budget {
                    bytes += body.count
                    try? body.write(to: BadgePictures.file(for: url, in: folder), options: .atomic)
                }
                done += 1
                await progress(Status(done: done, total: pictures.count))
                next()
            }
        }
        return status(pack, in: root)
    }

    /// Deletes the downloaded copy. Returns its pictures, so the caller can drop them from memory too.
    @discardableResult public static func remove(_ pack: URL) async -> [URL] {
        await Task.detached(priority: .utility) { remove(pack, in: directory) }.value
    }

    @discardableResult static func remove(_ pack: URL, in root: URL) -> [URL] {
        let pictures = packData(pack, in: root).flatMap { try? BadgePack(data: $0) }?.pictures ?? []
        try? FileManager.default.removeItem(at: folder(pack, in: root))
        return pictures
    }
}
