import Compression
import Foundation

/// ZIP and CBZ comics read in place: the central directory from the end of the file (ZIP64 too, for archives past
/// 4 GB or 65,535 files), then each page by its own range. Stored pages are the bytes as they are; deflated ones are
/// inflated with Apple's Compression (raw DEFLATE).
enum ComicZip {
    /// The archive's files in its directory's order.
    static func index(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        let size = bytes.size
        guard size >= 22 else { throw ComicArchiveError.notArchive }
        // The end record is in the last 64 KiB and 22 bytes (its comment can be that long), the ZIP64 locator just before.
        let tailStart = max(0, size - 65_557 - 20)
        let tail = try await bytes.read(exactly: Int(size - tailStart), at: tailStart)
        var end = tail.count - 22
        while end >= 0 {
            if tail.byte(end) == 0x50, tail.le32(end) == 0x0605_4B50, end + 22 + Int(tail.le16(end + 20)) <= tail.count { break }
            end -= 1
        }
        guard end >= 0 else { throw ComicArchiveError.notArchive }
        let endOffset = tailStart + Int64(end)
        var count = Int64(tail.le16(end + 10)), directorySize = Int64(tail.le32(end + 12)), directoryOffset = Int64(tail.le32(end + 16))
        var zip64 = false
        if end >= 20, tail.le32(end - 20) == 0x0706_4B50 {
            // 64-bit fields are clamped: a damaged or crafted archive must not trap the conversion or the sums below.
            let recordOffset = Int64(clamping: tail.le64(end - 20 + 8))
            if recordOffset >= 0, recordOffset <= size - 56 {
                let record = try await bytes.read(exactly: 56, at: recordOffset)
                if record.le32(0) == 0x0606_4B50 {
                    count = Int64(clamping: record.le64(32)); directorySize = Int64(clamping: record.le64(40))
                    directoryOffset = Int64(clamping: record.le64(48))
                    zip64 = true
                }
            }
        }
        guard directorySize >= 0, directorySize <= 96 << 20, count >= 0, count <= 400_000 else { throw ComicArchiveError.tooLarge }
        guard directoryOffset >= 0, directoryOffset <= size else { throw ComicArchiveError.damaged }
        // An archive behind something else (a self-extracting stub): its offsets count from the archive's own start.
        var shift: Int64 = 0
        if !zip64, directoryOffset + directorySize < endOffset { shift = endOffset - directorySize - directoryOffset }
        guard directoryOffset + shift >= 0, directoryOffset + shift + directorySize <= size else { throw ComicArchiveError.damaged }
        let directory = try await bytes.read(exactly: Int(directorySize), at: directoryOffset + shift)

        struct Raw { var name: Data; var unicode: String?; var utf8: Bool; var entry: ComicArchiveEntry; var folder: Bool }
        var raws: [Raw] = []
        var position = 0, ordinal = 0
        while position + 46 <= directory.count, directory.le32(position) == 0x0201_4B50 {
            let flags = directory.le16(position + 8), method = Int(directory.le16(position + 10))
            var packed = Int64(directory.le32(position + 20)), unpacked = Int64(directory.le32(position + 24))
            let nameLength = Int(directory.le16(position + 28)), extraLength = Int(directory.le16(position + 30))
            let commentLength = Int(directory.le16(position + 32))
            var offset = Int64(directory.le32(position + 42))
            let name = directory.bytes(position + 46, nameLength)
            let extra = directory.bytes(position + 46 + nameLength, extraLength)
            var unicode: String?
            // Extra fields: ZIP64 sizes and offset (in that order, each only when its 32-bit field is full), and
            // Info-ZIP's UTF-8 copy of the name, which archivers add beside a name in the system's code page.
            var at = 0
            while at + 4 <= extra.count {
                let id = extra.le16(at), length = Int(extra.le16(at + 2))
                let field = extra.bytes(at + 4, length)
                if id == 0x0001 {
                    var cursor = 0
                    if unpacked == 0xFFFF_FFFF { unpacked = Int64(clamping: field.le64(cursor)); cursor += 8 }
                    if packed == 0xFFFF_FFFF { packed = Int64(clamping: field.le64(cursor)); cursor += 8 }
                    if offset == 0xFFFF_FFFF { offset = Int64(clamping: field.le64(cursor)); cursor += 8 }
                } else if id == 0x7075, field.count > 5, field.byte(0) == 1 {
                    unicode = String(data: field.bytes(5, field.count - 5), encoding: .utf8)
                }
                at += 4 + length
            }
            // Sizes and places outside the file are damage: such an entry is left out.
            let usable = packed >= 0 && unpacked >= 0 && offset >= 0 && offset <= size - shift && packed <= size
            guard usable else { ordinal += 1; position += 46 + nameLength + extraLength + commentLength; continue }
            let entry = ComicArchiveEntry(path: "", size: unpacked, packed: packed, offset: offset + shift, dataOffset: nil, method: method,
                                          encrypted: flags & 0x1 != 0, ordinal: ordinal, nameLength: nameLength)
            let folder = name.last == UInt8(ascii: "/") || name.last == UInt8(ascii: "\\")
            raws.append(Raw(name: name, unicode: unicode, utf8: flags & 0x800 != 0, entry: entry, folder: folder))
            ordinal += 1
            position += 46 + nameLength + extraLength + commentLength
        }
        let encoding = ComicText.encoding(raws.filter { !$0.utf8 && $0.unicode == nil }.map(\.name))
        let entries: [ComicArchiveEntry] = raws.compactMap { raw in
            guard !raw.folder else { return nil }
            var entry = raw.entry
            entry.path = raw.unicode ?? (raw.utf8 ? String(decoding: raw.name, as: UTF8.self) : ComicText.decode(raw.name, encoding))
            entry.path = entry.path.replacingOccurrences(of: "\\", with: "/")
            return entry.path.isEmpty ? nil : entry
        }
        return ComicArchiveIndex(format: .zip, solid: false, entries: entries)
    }

    /// Where an entry's data starts: after its local header, whose extra field can differ from the directory's.
    static func dataOffset(_ entry: ComicArchiveEntry, in bytes: any RandomAccessBytes) async throws -> Int64 {
        let header = try await bytes.read(exactly: 30, at: entry.offset)
        guard header.le32(0) == 0x0403_4B50 else { throw ComicArchiveError.damaged }
        return entry.offset + 30 + Int64(header.le16(26)) + Int64(header.le16(28))
    }

    /// An entry's bytes: stored ones as they are, deflated ones inflated. The local header and the data come in one
    /// read when the header's extra field is no longer than usual.
    static func data(_ entry: ComicArchiveEntry, in bytes: any RandomAccessBytes) async throws -> Data {
        guard !entry.encrypted else { throw ComicArchiveError.encrypted }
        guard entry.method == 0 || entry.method == 8 else { throw ComicArchiveError.unsupported }
        guard entry.packed >= 0, entry.size >= 0 else { throw ComicArchiveError.damaged }
        // A page, never past the page limit; its packed form gets a little room over it, as a deflated
        // page that doesn't compress is stored a touch larger than itself.
        guard entry.size <= ComicFiles.pageLimit, entry.packed <= ComicFiles.pageLimit + (1 << 20) else { throw ComicArchiveError.pageTooLarge }
        let slack = 30 + entry.nameLength + 256
        let block = try await bytes.read(at: entry.offset, count: slack + Int(entry.packed))
        guard block.count >= 30, block.le32(0) == 0x0403_4B50 else { throw ComicArchiveError.damaged }
        let start = 30 + Int(block.le16(26)) + Int(block.le16(28))
        let packed: Data
        if start + Int(entry.packed) <= block.count {
            packed = block.bytes(start, Int(entry.packed))
        } else {
            packed = try await bytes.read(exactly: Int(entry.packed), at: entry.offset + Int64(start))
        }
        if entry.method == 0 { return packed }
        return try inflate(packed, size: Int(entry.size))
    }

    /// Raw DEFLATE to a known size.
    static func inflate(_ packed: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size,
                                          source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ComicArchiveError.damaged }
        return output
    }

    /// A deflated entry inflated into a file a megabyte at a time: an archive packed inside another, too large to
    /// hold in memory.
    static func inflate(_ entry: ComicArchiveEntry, in bytes: any RandomAccessBytes, to file: FileHandle) async throws {
        let start = try await dataOffset(entry, in: bytes)
        if entry.method == 0 {
            var done: Int64 = 0
            while done < entry.packed {
                try Task.checkCancellation()
                let piece = try await bytes.read(exactly: Int(min(1 << 20, entry.packed - done)), at: start + done)
                try file.write(contentsOf: piece)
                done += Int64(piece.count)
            }
            return
        }
        guard entry.method == 8 else { throw ComicArchiveError.unsupported }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ComicArchiveError.damaged }
        defer { compression_stream_destroy(stream) }
        let chunk = 1 << 20
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var read: Int64 = 0, written: Int64 = 0
        var finished = false
        while !finished {
            try Task.checkCancellation()
            let piece = read < entry.packed ? try await bytes.read(exactly: Int(min(Int64(chunk), entry.packed - read)), at: start + read) : Data()
            read += Int64(piece.count)
            let last = read >= entry.packed
            try piece.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(buffer)
                stream.pointee.src_size = raw.count
                repeat {
                    stream.pointee.dst_ptr = buffer
                    stream.pointee.dst_size = chunk
                    let status = compression_stream_process(stream, last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    guard status != COMPRESSION_STATUS_ERROR else { throw ComicArchiveError.damaged }
                    let produced = chunk - stream.pointee.dst_size
                    if produced > 0 { try file.write(contentsOf: Data(bytesNoCopy: buffer, count: produced, deallocator: .none)) }
                    written += Int64(produced)
                    if status == COMPRESSION_STATUS_END { finished = true; break }
                    if last, produced == 0, stream.pointee.src_size == 0 { throw ComicArchiveError.damaged }
                } while stream.pointee.src_size > 0 || (last && stream.pointee.dst_size == 0)
            }
        }
        guard written == entry.size else { throw ComicArchiveError.damaged }
    }
}
