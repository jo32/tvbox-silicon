import CArchive
import Foundation

/// Compressed RAR pages and 7-Zip archives, unpacked by the libarchive every Apple SDK ships (`CArchive`). libarchive
/// reads through callbacks that read a `RandomAccessBytes` (seeking and skipping are just moving the position), so it
/// reads the ranges it needs, through the same block cache, and never the whole file to begin with. libarchive is
/// synchronous: it runs on a queue of its own, and each read waits there for the async read it asked for.
enum ComicLibArchive {
    private static let queue = DispatchQueue(label: "tvbox.comics.libarchive", qos: .userInitiated, attributes: .concurrent)
    /// The most one entry may unpack to in memory: the same bound a ZIP page already has
    /// (`ComicZip.data`), so a RAR page is not the one format with no ceiling.
    private static let memoryLimit: Int64 = 512 << 20
    /// The most unpacking to files may write, one entry or a whole solid archive: the comics cache's
    /// own limit, which trimming only enforces between unpacks, never during one.
    private static let fileLimit: Int64 = ComicCache.limit

    /// A 7-Zip archive's files. Its directory is at the end; libarchive seeks to it.
    static func index7z(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        try await run(bytes) { archive, input in
            var entries: [ComicArchiveEntry] = [], ordinal = 0
            while true {
                if input.stop.isStopped { throw CancellationError() }
                var entry: OpaquePointer?
                let status = archive_read_next_header(archive, &entry)
                if status == CARCHIVE_EOF { break }
                guard status >= CARCHIVE_WARN, let entry else { throw input.failure ?? failure(archive) }
                // The same entry bound a ZIP directory has: a crafted 7-Zip header must not grow
                // this list without limit.
                guard ordinal <= 400_000 else { throw ComicArchiveError.tooLarge }
                if archive_entry_filetype(entry) & S_IFMT == S_IFREG, let path = name(entry) {
                    entries.append(ComicArchiveEntry(path: path, size: archive_entry_size(entry), packed: archive_entry_size(entry), offset: 0,
                                                     dataOffset: nil, method: 1, encrypted: archive_entry_is_encrypted(entry) != 0, ordinal: ordinal))
                }
                ordinal += 1
            }
            return ComicArchiveIndex(format: .sevenZip, solid: true, entries: entries)
        }
    }

    /// One entry of a RAR archive that isn't solid, unpacked on its own: the archive's head and the entry's block are
    /// read as one file, in which it is the first entry. `file`, when given, takes the bytes instead of memory.
    static func unpackAlone(_ entry: ComicArchiveEntry, of index: ComicArchiveIndex, in bytes: any RandomAccessBytes,
                            to file: FileHandle? = nil) async throws -> Data {
        guard let dataOffset = entry.dataOffset else { throw ComicArchiveError.unsupported }
        guard entry.size >= 0, entry.packed >= 0, entry.offset >= 0, dataOffset >= 0 else { throw ComicArchiveError.damaged }
        // Refused from its declared size, before anything is read or reserved: into memory a page
        // gets the ZIP page bound, into a file (a nested archive) the cache's bound. What actually
        // comes out is counted against the same bound in `copy`, so a header that lies about its
        // size is stopped as it arrives, not after it has filled memory or disk.
        let limit = file == nil ? Self.memoryLimit : Self.fileLimit
        guard entry.size <= limit else { throw ComicArchiveError.tooLarge }
        // libarchive reads a little past an entry's data before handing it over: what follows in the archive (the next
        // header) comes too, and zeros where the archive ends.
        let (end, overflow) = dataOffset.addingReportingOverflow(entry.packed)
        guard !overflow else { throw ComicArchiveError.damaged }
        let joined = JoinedBytes(parts: [bytes.slice(0, index.head), bytes.slice(entry.offset, end - entry.offset + 4096),
                                         ZeroBytes(size: 4096).slice(0, max(0, end + 4096 - bytes.size))])
        let sink = file.map(FileSink.init)
        return try await run(joined) { archive, input in
            var header: OpaquePointer?
            let status = archive_read_next_header(archive, &header)
            guard status >= CARCHIVE_WARN, let header else { throw input.failure ?? failure(archive) }
            if archive_entry_is_encrypted(header) != 0 { throw ComicArchiveError.encrypted }
            var data = Data()
            // A capacity hint, not an allocation order from the archive's header: `Data` grows as bytes arrive.
            if sink == nil { data.reserveCapacity(Int(clamping: min(entry.size, 16 << 20))) }
            let written = try copy(archive, input, limit: min(entry.size, limit)) { piece in
                if let sink { try sink.handle.write(contentsOf: piece) }
                // In memory it is a page: one whose directory size lied is stopped at the page limit
                // as it arrives, not held whole and measured after. To a file it is an archive inside
                // another, which may weigh far more than a page.
                else if Int64(data.count + piece.count) <= ComicFiles.pageLimit { data.append(piece) }
                else { throw ComicArchiveError.pageTooLarge }
            }
            if written != entry.size { throw ComicArchiveError.damaged }
            return data
        }
    }

    /// Unpacks the archive from its start, as a solid RAR or a 7-Zip archive must be read, writing each entry whose
    /// ordinal is `wanted` to `folder/<ordinal>` and calling `done` with it. Entries already there are passed over;
    /// `goOn` is asked between entries, and stops the unpacking when nobody reads the archive any more. True when it
    /// reached the archive's end.
    @discardableResult
    static func unpack(_ bytes: any RandomAccessBytes, into folder: URL, wanted: Set<Int>,
                       goOn: @escaping @Sendable () -> Bool, done: @escaping @Sendable (Int) -> Void) async throws -> Bool {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await run(bytes) { archive, input in
            var ordinal = -1
            // What this archive has unpacked into `folder`, counting what an earlier run left there:
            // the whole archive is bounded by the cache limit, so a solid archive of small entries
            // cannot write past it a page at a time, and resuming does not earn a second allowance.
            var unpacked = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            while goOn() {
                if input.stop.isStopped { throw CancellationError() }
                var header: OpaquePointer?
                let status = archive_read_next_header(archive, &header)
                if status == CARCHIVE_EOF { return true }
                guard status >= CARCHIVE_WARN, let header else { throw input.failure ?? failure(archive) }
                ordinal += 1
                guard wanted.contains(ordinal), archive_entry_filetype(header) & S_IFMT == S_IFREG else { continue }
                let target = folder.appending(component: "\(ordinal)")
                if FileManager.default.fileExists(atPath: target.path) { done(ordinal); continue }
                if archive_entry_is_encrypted(header) != 0 { throw ComicArchiveError.encrypted }
                let part = folder.appending(component: "\(ordinal).part")
                FileManager.default.createFile(atPath: part.path, contents: nil)
                let handle = try FileHandle(forWritingTo: part)
                do {
                    // One entry is bounded by its declared size when it declares one, and by what
                    // is left of the archive's allowance either way; `copy` counts what arrives.
                    let declared = archive_entry_size_is_set(header) != 0 ? archive_entry_size(header) : nil
                    if let declared, declared < 0 { throw ComicArchiveError.damaged }
                    let written = try copy(archive, input, limit: min(declared ?? Self.fileLimit, Self.fileLimit - unpacked)) {
                        try handle.write(contentsOf: $0)
                    }
                    if let declared, written != declared { throw ComicArchiveError.damaged }
                    unpacked += written
                    try handle.close()
                } catch {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: part)
                    throw error
                }
                try FileManager.default.moveItem(at: part, to: target)
                done(ordinal)
            }
            return false
        }
    }

    // MARK: Running libarchive

    private final class FileSink: @unchecked Sendable {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
    }

    /// Copies one entry out, counting what arrives: past `limit` it throws instead of writing, so
    /// the bound holds however the header described the entry. Cancellation is asked between
    /// chunks, so a reader who went away stops a long unpack at the next megabyte.
    @discardableResult
    private static func copy(_ archive: OpaquePointer, _ input: ArchiveInput, limit: Int64,
                             _ write: (Data) throws -> Void) throws -> Int64 {
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var total: Int64 = 0
        while true {
            if input.stop.isStopped { throw CancellationError() }
            let count = archive_read_data(archive, buffer, size)
            if count == 0 { return total }
            guard count > 0 else { throw input.failure ?? failure(archive) }
            total += Int64(count)
            guard total <= limit else { throw ComicArchiveError.tooLarge }
            try write(Data(bytesNoCopy: buffer, count: count, deallocator: .none))
        }
    }

    private static func name(_ entry: OpaquePointer) -> String? {
        let raw = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)
        return raw.map { String(cString: $0).replacingOccurrences(of: "\\", with: "/") }
    }

    private static func failure(_ archive: OpaquePointer) -> Error {
        let message = archive_error_string(archive).map { String(cString: $0) } ?? ""
        Diagnostics.shared.record(.warning, "comics", "libarchive \(message.prefix(160))")
        if message.localizedCaseInsensitiveContains("encrypt") || message.localizedCaseInsensitiveContains("passphrase") { return ComicArchiveError.encrypted }
        if message.localizedCaseInsensitiveContains("multivolume") || message.localizedCaseInsensitiveContains("multi-volume") { return ComicArchiveError.multiVolume }
        if message.localizedCaseInsensitiveContains("unsupported") { return ComicArchiveError.unsupported }
        return ComicArchiveError.damaged
    }

    /// Runs libarchive on its queue. Cancelling the caller sets `stop`: a read waiting on the
    /// network gives up at once (`ArchiveInput.read`), and the unpacking itself stops between
    /// entries and between chunks. libarchive is synchronous, so a single decompression chunk
    /// already running still finishes before the cancellation lands.
    private static func run<T: Sendable>(_ bytes: any RandomAccessBytes,
                                         _ body: @escaping @Sendable (OpaquePointer, ArchiveInput) throws -> T) async throws -> T {
        let stop = ArchiveStop()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        let input = ArchiveInput(bytes, stop: stop)
                        return try withExtendedLifetime(input) {
                            guard let archive = archive_read_new() else { throw ComicArchiveError.damaged }
                            defer { archive_read_free(archive) }
                            archive_read_support_format_rar(archive)
                            archive_read_support_format_rar5(archive)
                            archive_read_support_format_7zip(archive)
                            archive_read_set_read_callback(archive, readBytes)
                            archive_read_set_seek_callback(archive, seekBytes)
                            archive_read_set_skip_callback(archive, skipBytes)
                            archive_read_set_callback_data(archive, Unmanaged.passUnretained(input).toOpaque())
                            guard archive_read_open1(archive) == CARCHIVE_OK else { throw input.failure ?? failure(archive) }
                            return try body(archive, input)
                        }
                    })
                }
            }
        } onCancel: {
            stop.stop()
        }
    }
}

/// Whether the caller still wants this unpacking: set from the cancelling task, read on
/// libarchive's queue and in its read callback.
private final class ArchiveStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// Where libarchive reads: a position in the bytes, and the buffer the last read left for it.
private final class ArchiveInput: @unchecked Sendable {
    let bytes: any RandomAccessBytes
    let stop: ArchiveStop
    var position: Int64 = 0
    var failure: Error?
    private static let capacity = 256 << 10
    /// One read of 256 KB may take this long before the unpacking gives up on it. The whole
    /// unpacking has no deadline — a large archive on a slow drive is legitimate — but a single
    /// read that never answers must not hold libarchive's queue (and the reader) forever.
    private static let readTimeout: TimeInterval = 120
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)

    init(_ bytes: any RandomAccessBytes, stop: ArchiveStop) { self.bytes = bytes; self.stop = stop }
    deinit { buffer.deallocate() }

    func read(_ target: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
        guard position < bytes.size else { return 0 }
        let bytes = bytes, offset = position, count = Int(min(Int64(Self.capacity), bytes.size - position))
        let deadline = Date().addingTimeInterval(Self.readTimeout)
        do {
            // `SpeechWait` polls while it waits, as FFmpeg's reads do: cancellation and the
            // deadline above both cut a hung read instead of waiting on it without bound.
            let stopFlag = stop
            let data = try SpeechWait.run(cancelled: { stopFlag.isStopped || Date() >= deadline }) {
                try await bytes.read(at: offset, count: count)
            }
            guard !data.isEmpty else { return 0 }
            // Never more than the buffer holds, whatever a source returns.
            let length = min(data.count, count)
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: length)
            target.pointee = UnsafeRawPointer(buffer)
            position += Int64(length)
            return length
        } catch {
            // A read cut by the deadline is a timeout, not the cancellation `SpeechWait` threw.
            failure = !stop.isStopped && Date() >= deadline ? URLError(.timedOut) : error
            return Int(CARCHIVE_FATAL)
        }
    }

    func seek(_ offset: Int64, _ whence: Int32) -> Int64 {
        // Offsets come from the archive's own headers: a sum past Int64 is damage, not a trap.
        let (target, overflow): (Int64, Bool)
        switch whence {
        case SEEK_SET: (target, overflow) = (offset, false)
        case SEEK_CUR: (target, overflow) = position.addingReportingOverflow(offset)
        case SEEK_END: (target, overflow) = bytes.size.addingReportingOverflow(offset)
        default: return Int64(CARCHIVE_FATAL)
        }
        guard !overflow, target >= 0 else { return Int64(CARCHIVE_FATAL) }
        position = target
        return target
    }

    func skip(_ request: Int64) -> Int64 {
        let skipped = max(0, min(request, bytes.size - position))
        position += skipped
        return skipped
    }
}

private let readBytes: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeRawPointer?>?) -> Int = { _, client, target in
    guard let client, let target else { return Int(CARCHIVE_FATAL) }
    return Unmanaged<ArchiveInput>.fromOpaque(client).takeUnretainedValue().read(target)
}

private let seekBytes: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int64, Int32) -> Int64 = { _, client, offset, whence in
    guard let client else { return Int64(CARCHIVE_FATAL) }
    return Unmanaged<ArchiveInput>.fromOpaque(client).takeUnretainedValue().seek(offset, whence)
}

private let skipBytes: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int64) -> Int64 = { _, client, request in
    guard let client else { return 0 }
    return Unmanaged<ArchiveInput>.fromOpaque(client).takeUnretainedValue().skip(request)
}

/// Zeros, after an archive's end.
struct ZeroBytes: RandomAccessBytes {
    let size: Int64
    func read(at offset: Int64, count: Int) async throws -> Data {
        Data(count: Int(max(0, min(Int64(count), size - offset))))
    }
}

