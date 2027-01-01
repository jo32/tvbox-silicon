import Foundation
import os

/// The comic archives open now, by where they are: a few at a time, each with its bytes (and their block cache) and
/// table of contents, so turning pages doesn't open the archive again. An archive inside another opens through its
/// parent: one stored as it is reads as a range of the parent, without copying; a compressed one is unpacked to a cache
/// file first.
actor ComicArchives {
    static let shared = ComicArchives()
    private var open: [String: Task<OpenComicArchive, Error>] = [:]
    private var order: [String] = []
    private static let kept = 8

    /// `fresh` reopens the archive instead of taking the copy already open: the file on the
    /// drive may have been replaced under the same id since it was opened (#11626).
    func archive(_ location: ComicLocation, fresh: Bool = false) async throws -> OpenComicArchive {
        if fresh { forget(location) }
        let key = location.key
        if let task = open[key] {
            order.removeAll { $0 == key }; order.append(key)
            do { return try await task.value } catch { if open[key] == task { open[key] = nil }; throw error }
        }
        let task = Task { try await Self.make(location, fresh: fresh) }
        open[key] = task; order.append(key)
        while order.count > Self.kept { open[order.removeFirst()] = nil }
        do { return try await task.value } catch {
            if open[key] == task { open[key] = nil; order.removeAll { $0 == key } }
            throw error
        }
    }

    /// Forgets the open archives (tests).
    func reset() { open = [:]; order = []; provided = [:] }

    /// Forgets one archive and the archives inside it: its file was replaced, so what is open
    /// is the old copy's table of contents, not the new one's.
    func forget(_ location: ComicLocation) {
        let keys = open.keys.filter { $0 == location.key || $0.hasPrefix(location.key + "\n") }
        for key in keys { open[key] = nil }
        order.removeAll { keys.contains($0) }
    }

    /// Bytes read for a drive's file instead of asking its drive (tests).
    private var provided: [String: any RandomAccessBytes] = [:]
    func provide(_ bytes: any RandomAccessBytes, for location: ComicLocation) { provided[location.key] = bytes }
    private func providedBytes(_ key: String) -> (any RandomAccessBytes)? { provided[key] }

    private static func make(_ location: ComicLocation, fresh: Bool = false) async throws -> OpenComicArchive {
        let bytes: any RandomAccessBytes
        if let last = location.inner.last {
            var outer = location
            outer.inner.removeLast()
            bytes = try await shared.archive(outer, fresh: fresh).nested(last, key: location.key)
        } else if let given = await shared.providedBytes(location.key) {
            bytes = given
        } else {
            bytes = try await ComicFiles.bytes(location)
        }
        let index = try await ComicCache.index(location, bytes: bytes, fresh: fresh)
        return OpenComicArchive(location: location, bytes: bytes, index: index)
    }
}

final class OpenComicArchive: Sendable {
    let location: ComicLocation
    let bytes: any RandomAccessBytes
    let index: ComicArchiveIndex
    private let byPath: [String: ComicArchiveEntry]
    /// Solid RAR and 7-Zip archives: unpacked in order into the cache, a page waiting for its turn.
    private let unpacking: ComicUnpacking?

    init(location: ComicLocation, bytes: any RandomAccessBytes, index: ComicArchiveIndex) {
        self.location = location; self.bytes = bytes; self.index = index
        byPath = Dictionary(index.entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(index.entries.filter { ComicNames.isImage($0.path) || ComicNames.isArchive($0.path) }.map(\.ordinal))
        unpacking = index.solid || index.format == .sevenZip
            ? ComicUnpacking(bytes: bytes, folder: ComicCache.folder("Unpacked", location.key + "|\(bytes.size)"), wanted: wanted) : nil
    }

    func entry(_ path: String) throws -> ComicArchiveEntry {
        guard let entry = byPath[path] else { throw ComicArchiveError.damaged }
        guard !entry.encrypted else { throw ComicArchiveError.encrypted }
        return entry
    }

    /// A page's bytes. One past the page limit is refused from its directory size alone, before any
    /// of it is read, unpacked or held in memory, whichever format the archive is.
    func data(_ path: String) async throws -> Data {
        let entry = try entry(path)
        guard entry.size <= ComicFiles.pageLimit else { throw ComicArchiveError.pageTooLarge }
        switch index.format {
        case .zip: return try await ComicZip.data(entry, in: bytes)
        case .rar4 where entry.isStored, .rar5 where entry.isStored:
            guard let start = entry.dataOffset else { throw ComicArchiveError.damaged }
            return try await bytes.read(exactly: Int(entry.size), at: start)
        case .rar4 where index.solid:
            // libarchive has no solid RAR 4 (its stored pages read above all the same).
            throw ComicArchiveError.solidRar4
        case .rar4, .rar5 where !index.solid:
            return try await ComicLibArchive.unpackAlone(entry, of: index, in: bytes)
        default:
            guard let unpacking else { throw ComicArchiveError.unsupported }
            let file = try await unpacking.file(entry.ordinal)
            return try Data(contentsOf: file, options: .mappedIfSafe)
        }
    }

    /// An archive inside this one, as bytes to read: a range of this one's when stored as it is, else unpacked into
    /// the cache (once; it stays for next time).
    func nested(_ path: String, key: String) async throws -> any RandomAccessBytes {
        let entry = try entry(path)
        switch index.format {
        case .zip where entry.isStored:
            return bytes.slice(try await ComicZip.dataOffset(entry, in: bytes), entry.size)
        case .rar4 where entry.isStored, .rar5 where entry.isStored:
            guard let start = entry.dataOffset else { throw ComicArchiveError.damaged }
            return bytes.slice(start, entry.size)
        case .rar4 where index.solid: throw ComicArchiveError.solidRar4
        case .zip, .rar4, .rar5 where !index.solid:
            let file = ComicCache.folder("Nested", key + "|\(bytes.size)").appending(component: "archive")
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == entry.size { return try LocalFileBytes(file) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let part = file.appendingPathExtension("part")
            FileManager.default.createFile(atPath: part.path, contents: nil)
            let handle = try FileHandle(forWritingTo: part)
            do {
                if index.format == .zip { try await ComicZip.inflate(entry, in: bytes, to: handle) }
                else { _ = try await ComicLibArchive.unpackAlone(entry, of: index, in: bytes, to: handle) }
                try handle.close()
            } catch {
                try? handle.close(); try? FileManager.default.removeItem(at: part)
                throw error
            }
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: part, to: file)
            Diagnostics.shared.record(.info, "comics", "unpacked a nested archive of \(entry.size) bytes")
            return try LocalFileBytes(file)
        default:
            guard let unpacking else { throw ComicArchiveError.unsupported }
            return try LocalFileBytes(try await unpacking.file(entry.ordinal))
        }
    }
}

/// A solid RAR or 7-Zip archive unpacked from its start into the cache, as such archives must be: their pages depend on
/// those before them. Pages show as they come out, the first ones at once; a page further on waits for its turn. The
/// unpacking stops when nobody has asked for a page in two minutes and no page is being waited for, and picks up (from
/// the start, passing over what is already unpacked) when asked again.
actor ComicUnpacking {
    private let bytes: any RandomAccessBytes
    private let folder: URL
    private let wanted: Set<Int>
    private let idle: TimeInterval
    private var waiters: [Int: [UUID: CheckedContinuation<URL, Error>]] = [:]
    var waitingCount: Int { waiting.withLock { $0 } }
    private var running = false
    private let asked = OSAllocatedUnfairLock(initialState: Date())
    /// Pages being waited for, read by the unpacking between entries: a waiter is a reader still there, however long
    /// the unpacking to its page takes, so it must not stop for want of a newer ask and restart into the same stop.
    private let waiting = OSAllocatedUnfairLock(initialState: 0)

    init(bytes: any RandomAccessBytes, folder: URL, wanted: Set<Int>, idle: TimeInterval = 120) {
        self.bytes = bytes; self.folder = folder; self.wanted = wanted; self.idle = idle
    }

    func file(_ ordinal: Int) async throws -> URL {
        try Task.checkCancellation()
        asked.withLock { $0 = Date() }
        let file = folder.appending(component: "\(ordinal)")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard wanted.contains(ordinal) else { throw ComicArchiveError.damaged }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.withLock { $0 += 1 }
                waiters[ordinal, default: [:]][id] = continuation
                start()
            }
        } onCancel: { Task { await self.cancel(ordinal, id: id) } }
    }

    private func cancel(_ ordinal: Int, id: UUID) {
        guard let waiter = waiters[ordinal]?.removeValue(forKey: id) else { return }
        if waiters[ordinal]?.isEmpty == true { waiters[ordinal] = nil }
        waiting.withLock { $0 -= 1 }
        waiter.resume(throwing: CancellationError())
    }

    private func start() {
        guard !running else { return }
        running = true
        ComicCache.trim(keeping: folder)
        let bytes = bytes, folder = folder, wanted = wanted, asked = asked, waiting = waiting, idle = idle
        Task.detached(priority: .userInitiated) {
            do {
                let ended = try await ComicLibArchive.unpack(bytes, into: folder, wanted: wanted,
                                                             goOn: { waiting.withLock { $0 } > 0 || Date().timeIntervalSince(asked.withLock { $0 }) < idle },
                                                             done: { ordinal in Task { await self.finished(ordinal) } })
                await self.stopped(ended ? ComicArchiveError.damaged : nil)
            } catch {
                await self.stopped(error)
            }
        }
    }

    private func finished(_ ordinal: Int) {
        let file = folder.appending(component: "\(ordinal)")
        guard let resumed = waiters.removeValue(forKey: ordinal)?.values else { return }
        waiting.withLock { $0 -= resumed.count }
        for waiter in resumed { waiter.resume(returning: file) }
    }

    /// The unpacking ended: pages still waited for failed, or (when it stopped for want of readers) start it again.
    private func stopped(_ failure: Error?) {
        running = false
        // Pages that came out just before it ended.
        for ordinal in waiters.keys where FileManager.default.fileExists(atPath: folder.appending(component: "\(ordinal)").path) { finished(ordinal) }
        guard !waiters.isEmpty else { return }
        if let failure {
            Diagnostics.shared.record(.warning, "comics", "unpacking stopped: \(failure.localizedDescription)")
            let resumed = waiters.values.flatMap(\.values)
            waiting.withLock { $0 -= resumed.count }
            for waiter in resumed { waiter.resume(throwing: failure) }
            waiters = [:]
        } else {
            start()
        }
    }
}

/// The comics cache: tables of contents of remote archives, so a RAR opens at once the second time, and archives
/// unpacked from others (nested ones, solid ones), up to 2 GB, the least recently used going first.
enum ComicCache {
    static var root: URL { URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Comics", directoryHint: .isDirectory) }
    static let limit: Int64 = 2 << 30

    static func folder(_ kind: String, _ key: String) -> URL {
        root.appending(path: kind, directoryHint: .isDirectory).appending(path: PluginChecksum.sha256(Data(key.utf8)), directoryHint: .isDirectory)
    }

    static func index(_ location: ComicLocation, bytes: any RandomAccessBytes, fresh: Bool = false) async throws -> ComicArchiveIndex {
        let file = folder("Index", location.key + "|\(bytes.size)").appendingPathExtension("json")
        // Reading a folder on this device again costs nothing.
        let keeps = !location.drive.hasPrefix("local.")
        // `fresh` reads the table of contents from the bytes again: the cached index is keyed by
        // where the file is and its size, and a replacement on the drive can share both.
        if !fresh, keeps, let data = try? Data(contentsOf: file), let index = try? JSONDecoder().decode(ComicArchiveIndex.self, from: data) { return index }
        let started = ContinuousClock.now
        let index = try await freshIndex(bytes)
        Diagnostics.shared.record(.info, "comics", "index \(index.format.rawValue) solid=\(index.solid) entries=\(index.entries.count) in \(started.duration(to: .now))")
        if keeps, let data = try? JSONEncoder().encode(index) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return index
    }

    /// An archive's table of contents read from its own bytes, never the cached index: a file
    /// being verified before it replaces the kept copy must not pass on the old copy's index,
    /// which is keyed by where it is and its size, and a replacement can share both.
    static func freshIndex(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        let head = try await bytes.read(at: 0, count: 8)
        if head.starts(with: ComicRar.rar4) || head.starts(with: ComicRar.rar5) {
            return try await ComicRar.index(bytes)
        } else if head.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) {
            return try await ComicLibArchive.index7z(bytes)
        } else {
            return try await ComicZip.index(bytes)
        }
    }

    /// Drops the cached index of an archive whose file was replaced, at either copy's size.
    static func forgetIndex(_ location: ComicLocation, sizes: [Int64]) {
        for size in Set(sizes) {
            try? FileManager.default.removeItem(at: folder("Index", location.key + "|\(size)").appendingPathExtension("json"))
        }
    }

    /// Unpacked archives past the limit go, oldest first, all but `keeping`.
    static func trim(keeping: URL) {
        let manager = FileManager.default
        var folders: [(url: URL, size: Int64, date: Date)] = []
        for kind in ["Unpacked", "Nested"] {
            let parent = root.appending(path: kind, directoryHint: .isDirectory)
            for url in (try? manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let files = (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                folders.append((url, size, date))
            }
        }
        var total = folders.reduce(Int64(0)) { $0 + $1.size }
        for folder in folders.sorted(by: { $0.date < $1.date }) where total > limit && folder.url.standardizedFileURL != keeping.standardizedFileURL {
            try? manager.removeItem(at: folder.url)
            total -= folder.size
        }
    }

    static func clear() { try? FileManager.default.removeItem(at: root) }
}
