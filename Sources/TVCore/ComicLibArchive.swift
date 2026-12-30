import CArchive
import Foundation

/// Compressed RAR pages and 7-Zip archives, unpacked by the libarchive every Apple SDK ships (`CArchive`). libarchive
/// reads through callbacks that read a `RandomAccessBytes` (seeking and skipping are just moving the position), so it
/// reads the ranges it needs, through the same block cache, and never the whole file to begin with. libarchive is
/// synchronous: it runs on a queue of its own, and each read waits there for the async read it asked for.
enum ComicLibArchive {
    private static let queue = DispatchQueue(label: "tvbox.comics.libarchive", qos: .userInitiated, attributes: .concurrent)

    /// A 7-Zip archive's files. Its directory is at the end; libarchive seeks to it.
    static func index7z(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        try await run(bytes) { archive, input in
            var entries: [ComicArchiveEntry] = [], ordinal = 0
            while true {
                var entry: OpaquePointer?
                let status = archive_read_next_header(archive, &entry)
                if status == CARCHIVE_EOF { break }
                guard status >= CARCHIVE_WARN, let entry else { throw input.failure ?? failure(archive) }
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
        // libarchive reads a little past an entry's data before handing it over: what follows in the archive (the next
        // header) comes too, and zeros where the archive ends.
        let end = dataOffset + entry.packed
        let joined = JoinedBytes(parts: [bytes.slice(0, index.head), bytes.slice(entry.offset, end - entry.offset + 4096),
                                         ZeroBytes(size: 4096).slice(0, max(0, end + 4096 - bytes.size))])
        let sink = file.map(FileSink.init)
        return try await run(joined) { archive, input in
            var header: OpaquePointer?
            let status = archive_read_next_header(archive, &header)
            guard status >= CARCHIVE_WARN, let header else { throw input.failure ?? failure(archive) }
            if archive_entry_is_encrypted(header) != 0 { throw ComicArchiveError.encrypted }
            var data = Data()
            if sink == nil { data.reserveCapacity(Int(clamping: min(entry.size, ComicFiles.pageLimit))) }
            try copy(archive, input) { piece in
                if let sink { try sink.handle.write(contentsOf: piece) }
                // In memory it is a page: one whose directory size lied is stopped at the page limit
                // as it arrives, not held whole and measured after. To a file it is an archive inside
                // another, which may weigh far more than a page.
                else if Int64(data.count + piece.count) <= ComicFiles.pageLimit { data.append(piece) }
                else { throw ComicArchiveError.pageTooLarge }
            }
            if sink == nil, Int64(data.count) != entry.size { throw ComicArchiveError.damaged }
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
            while goOn() {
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
                    try copy(archive, input) { try handle.write(contentsOf: $0) }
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

    private static func copy(_ archive: OpaquePointer, _ input: ArchiveInput, _ write: (Data) throws -> Void) throws {
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = archive_read_data(archive, buffer, size)
            if count == 0 { return }
            guard count > 0 else { throw input.failure ?? failure(archive) }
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

    private static func run<T: Sendable>(_ bytes: any RandomAccessBytes,
                                         _ body: @escaping @Sendable (OpaquePointer, ArchiveInput) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let input = ArchiveInput(bytes)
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
    }
}

/// Where libarchive reads: a position in the bytes, and the buffer the last read left for it.
private final class ArchiveInput: @unchecked Sendable {
    let bytes: any RandomAccessBytes
    var position: Int64 = 0
    var failure: Error?
    private static let capacity = 256 << 10
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)

    init(_ bytes: any RandomAccessBytes) { self.bytes = bytes }
    deinit { buffer.deallocate() }

    func read(_ target: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
        guard position < bytes.size else { return 0 }
        let bytes = bytes, offset = position, count = Int(min(Int64(Self.capacity), bytes.size - position))
        do {
            let data = try Blocking.wait { try await bytes.read(at: offset, count: count) }
            guard !data.isEmpty else { return 0 }
            // Never more than the buffer holds, whatever a source returns.
            let length = min(data.count, count)
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: length)
            target.pointee = UnsafeRawPointer(buffer)
            position += Int64(length)
            return length
        } catch {
            failure = error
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

/// An async call waited for on a thread that may wait: libarchive's queue, never Swift's own threads.
enum Blocking {
    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}
