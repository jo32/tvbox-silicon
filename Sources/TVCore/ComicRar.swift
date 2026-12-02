import Foundation

/// RAR and CBR comics (RAR 4 and RAR 5) listed by walking their block headers: each file's header sits right before
/// its data, so listing reads one small range per file and nothing of the pages. Pages stored without compression
/// (most CBRs: JPEG doesn't compress) are then read by range like a ZIP's; compressed ones are unpacked by libarchive
/// (`ComicLibArchive`).
enum ComicRar {
    static let rar4 = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
    static let rar5 = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])

    static func index(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        let start = try await bytes.read(at: 0, count: 8)
        if start.starts(with: rar5) { return try await index5(bytes) }
        if start.starts(with: rar4) { return try await index4(bytes) }
        throw ComicArchiveError.notArchive
    }

    // MARK: RAR 4

    private static func index4(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        var position: Int64 = 7, ordinal = 0, solid = false, head: Int64?
        struct Raw { var name: Data; var unicode: String?; var entry: ComicArchiveEntry; var folder: Bool }
        var raws: [Raw] = []
        while position + 7 <= bytes.size {
            try Task.checkCancellation()
            let base = try await bytes.read(at: position, count: 64)
            guard base.count >= 7 else { break }
            let type = base.byte(2), flags = base.le16(3), headSize = Int64(base.le16(5))
            guard headSize >= 7 else { throw ComicArchiveError.damaged }
            let added: Int64 = flags & 0x8000 != 0 ? Int64(base.le32(7)) : 0
            guard added <= bytes.size else { throw ComicArchiveError.damaged }
            var next = position + headSize + added
            switch type {
            case 0x73:
                // The main header: solid (0x08), headers encrypted (0x80), a volume of a set (0x01).
                solid = flags & 0x0008 != 0
                if flags & 0x0080 != 0 { throw ComicArchiveError.encrypted }
            case 0x74:
                head = head ?? position
                let header = headSize <= Int64(base.count) ? base : try await bytes.read(exactly: Int(headSize), at: position)
                var packed = Int64(header.le32(7)), size = Int64(header.le32(11))
                let method = header.byte(25), nameSize = Int(header.le16(26))
                var nameAt = 32
                if flags & 0x0100 != 0 {
                    packed |= Int64(header.le32(32)) << 32; size |= Int64(header.le32(36)) << 32
                    nameAt = 40
                }
                // Sizes outside the file are damage (and would overflow the sums below).
                guard packed >= 0, size >= 0, packed <= bytes.size else { throw ComicArchiveError.damaged }
                if flags & 0x0003 != 0 { throw ComicArchiveError.multiVolume }
                let raw = header.bytes(nameAt, nameSize)
                var name = raw, unicode: String?
                if flags & 0x0200 != 0, let zero = raw.firstIndex(of: 0) {
                    name = raw[raw.startIndex..<zero]
                    unicode = decodeUnicode(name, Data(raw[(zero + 1)...]))
                } else if flags & 0x0200 != 0 {
                    unicode = String(data: raw, encoding: .utf8)
                }
                let dataOffset = position + headSize
                next = dataOffset + packed
                let entry = ComicArchiveEntry(path: "", size: size, packed: packed, offset: position, dataOffset: dataOffset,
                                              method: method == 0x30 ? 0 : 1, encrypted: flags & 0x0004 != 0, ordinal: ordinal)
                raws.append(Raw(name: Data(name), unicode: unicode, entry: entry, folder: flags & 0x00E0 == 0x00E0))
                ordinal += 1
            case 0x7B: next = bytes.size
            default: break
            }
            guard next > position else { throw ComicArchiveError.damaged }
            position = next
        }
        let encoding = ComicText.encoding(raws.filter { $0.unicode == nil }.map(\.name))
        let entries: [ComicArchiveEntry] = raws.compactMap { raw in
            guard !raw.folder else { return nil }
            var entry = raw.entry
            entry.path = (raw.unicode ?? ComicText.decode(raw.name, encoding)).replacingOccurrences(of: "\\", with: "/")
            return entry
        }
        return ComicArchiveIndex(format: .rar4, solid: solid, entries: entries, head: head ?? position)
    }

    /// RAR 4's Unicode names: the name in the system's code page, a zero, then UTF-16 coded against it.
    static func decodeUnicode(_ ascii: Data, _ coded: Data) -> String? {
        guard !coded.isEmpty else { return String(data: ascii, encoding: .utf8) }
        let plain = [UInt8](ascii), bytes = [UInt8](coded)
        let high = UInt16(bytes[0])
        var position = 1, flags: UInt8 = 0, bits = 0
        var output: [UInt16] = []
        while position < bytes.count {
            if bits == 0 { flags = bytes[position]; position += 1; bits = 8 }
            guard position < bytes.count else { break }
            switch flags >> 6 {
            case 0: output.append(UInt16(bytes[position])); position += 1
            case 1: output.append(UInt16(bytes[position]) | high << 8); position += 1
            case 2:
                guard position + 1 < bytes.count else { position = bytes.count; break }
                output.append(UInt16(bytes[position]) | UInt16(bytes[position + 1]) << 8); position += 2
            default:
                var length = Int(bytes[position]); position += 1
                if length & 0x80 != 0 {
                    guard position < bytes.count else { break }
                    let correction = bytes[position]; position += 1
                    length = (length & 0x7F) + 2
                    for _ in 0..<length where output.count < plain.count {
                        output.append(UInt16(plain[output.count] &+ correction) | high << 8)
                    }
                } else {
                    for _ in 0..<(length + 2) where output.count < plain.count { output.append(UInt16(plain[output.count])) }
                }
            }
            flags <<= 2; bits -= 2
        }
        return String(utf16CodeUnits: output, count: output.count)
    }

    // MARK: RAR 5

    private static func index5(_ bytes: any RandomAccessBytes) async throws -> ComicArchiveIndex {
        var position: Int64 = 8, ordinal = 0, solid = false, head: Int64?
        var entries: [ComicArchiveEntry] = []
        while position + 7 <= bytes.size {
            try Task.checkCancellation()
            let base = try await bytes.read(at: position, count: 512)
            var cursor = 4
            guard let headerSize = vint(base, &cursor), headerSize > 0, headerSize < 2 << 20 else { throw ComicArchiveError.damaged }
            let headerStart = position + Int64(cursor)
            let header = cursor + Int(headerSize) <= base.count ? base.bytes(cursor, Int(headerSize))
                : try await bytes.read(exactly: Int(headerSize), at: headerStart)
            var at = 0
            guard let type = vint(header, &at), let flags = vint(header, &at) else { throw ComicArchiveError.damaged }
            let extraSize = flags & 0x01 != 0 ? vint(header, &at) ?? 0 : 0
            let dataSize = flags & 0x02 != 0 ? vint(header, &at) ?? 0 : 0
            // vints are 64-bit: ones past the header or the file are damage, and would trap the conversions below.
            guard extraSize <= headerSize, dataSize <= UInt64(max(0, bytes.size)) else { throw ComicArchiveError.damaged }
            let dataOffset = headerStart + Int64(headerSize)
            switch type {
            case 1:
                let archive = vint(header, &at) ?? 0
                solid = archive & 0x04 != 0
                if archive & 0x01 != 0, archive & 0x02 != 0 { throw ComicArchiveError.multiVolume }
            case 2:
                head = head ?? position
                // Data that runs on from the previous volume or into the next.
                if flags & 0x18 != 0 { throw ComicArchiveError.multiVolume }
                guard let fileFlags = vint(header, &at), let size = vint(header, &at), vint(header, &at) != nil else { throw ComicArchiveError.damaged }
                if fileFlags & 0x02 != 0 { at += 4 }
                if fileFlags & 0x04 != 0 { at += 4 }
                guard let compression = vint(header, &at), vint(header, &at) != nil, let nameLength = vint(header, &at),
                      nameLength <= headerSize, size <= UInt64(Int64.max) else { throw ComicArchiveError.damaged }
                let name = String(decoding: header.bytes(at, Int(nameLength)), as: UTF8.self)
                // The extra area, at the header's end: a record of type 1 means the file is encrypted.
                var encrypted = false
                var extra = Int(headerSize) - Int(extraSize)
                while extraSize > 0, extra < Int(headerSize) {
                    let recordStart = extra
                    guard let recordSize = vint(header, &extra), recordSize > 0, recordSize <= headerSize,
                          let recordType = vint(header, &extra) else { break }
                    if recordType == 1 { encrypted = true }
                    extra = recordStart + lengthOfVint(header, recordStart) + Int(recordSize)
                }
                if fileFlags & 0x01 == 0 {
                    let method = Int((compression >> 7) & 0x07)
                    entries.append(ComicArchiveEntry(path: name.replacingOccurrences(of: "\\", with: "/"), size: Int64(size), packed: Int64(dataSize),
                                                     offset: position, dataOffset: dataOffset, method: method == 0 ? 0 : 1,
                                                     encrypted: encrypted, ordinal: ordinal))
                }
                ordinal += 1
            case 4: throw ComicArchiveError.encrypted
            case 5: return ComicArchiveIndex(format: .rar5, solid: solid, entries: entries, head: head ?? position)
            default: break
            }
            let next = dataOffset + Int64(dataSize)
            guard next > position else { throw ComicArchiveError.damaged }
            position = next
        }
        return ComicArchiveIndex(format: .rar5, solid: solid, entries: entries, head: head ?? position)
    }

    /// RAR 5's variable-length integers: seven bits a byte, lowest first, the top bit saying more follow.
    static func vint(_ data: Data, _ at: inout Int) -> UInt64? {
        var value: UInt64 = 0, shift: UInt64 = 0
        while at < data.count, shift < 70 {
            let byte = data.byte(at); at += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    private static func lengthOfVint(_ data: Data, _ at: Int) -> Int {
        var cursor = at
        _ = vint(data, &cursor)
        return cursor - at
    }
}
