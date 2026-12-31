import Foundation

public enum MediaPayload {
    /// Some HLS hosts disguise MPEG-TS segments as pictures: a small PNG, JPEG, GIF, BMP or WebP comes first, and the
    /// file is named `.png` or `.jpg`. FFmpeg skips to the first packet; AVPlayer may not (one behind a GIF never
    /// starts: its "G" is the packet sync byte). The bytes before the first of five packets in a row go. Regular
    /// images and media remain untouched.
    public static func transportStream(_ data: Data) -> Data {
        guard data.count >= 188 * 5, let limit = imagePrefixLimit(data) else { return data }
        // A real transport stream that happens to start like an image header is left alone.
        if (0..<5).allSatisfy({ data[data.startIndex + $0 * 188] == 0x47 }) { return data }
        let bytes = [UInt8](data.prefix(limit + 188 * 5))
        let end = min(limit, bytes.count - 188 * 4)
        guard end > 1 else { return data }
        for offset in 1..<end where (0..<5).allSatisfy({ bytes[offset + $0 * 188] == 0x47 }) {
            return Data(data.dropFirst(offset))
        }
        return data
    }

    /// How far into the bytes a disguising image may reach, when they start with one.
    static func imagePrefixLimit(_ data: Data) -> Int? {
        let head = [UInt8](data.prefix(12))
        guard head.count == 12 else { return nil }
        let png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        if head.starts(with: png) { return 64 << 10 }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return 64 << 10 }                  // JPEG
        if head.starts(with: Array("GIF8".utf8)) { return 64 << 10 }
        if head.starts(with: Array("BM".utf8)) { return 64 << 10 }
        if head.starts(with: Array("RIFF".utf8)), Array(head[8..<12]) == Array("WEBP".utf8) { return 64 << 10 }
        return nil
    }
}

/// Some IPTV encoders put two H.264 access unit delimiters before one picture. In TS, AVPlayer can then
/// show the reference picture before its B frames (0, 4, 1, 2, 3). Replace the extra delimiter with Annex B
/// trailing_zero_8bits. Packet sizes, PES lengths, offsets, timestamps and the coded picture all stay intact.
struct HLSVideoDelimiters {
    private var isTS: Bool?
    private var pending = Data()

    /// The proxy's first read includes the segment head. Hold at most one incomplete TS packet between writes.
    mutating func filter(_ data: Data, last: Bool = false) -> Data {
        let size = 188
        if isTS == nil {
            isTS = data.count >= 3 * size && (0..<3).allSatisfy { data[data.startIndex + $0 * size] == 0x47 }
        }
        guard isTS == true else { return data }
        var bytes = pending.isEmpty ? data : pending + data
        let tail = last ? 0 : bytes.count % size
        pending = Data(bytes.suffix(tail))
        bytes.removeLast(tail)
        for start in stride(from: bytes.startIndex, to: bytes.endIndex, by: size) {
            guard bytes.endIndex - start >= size else { break }
            if let extra = Self.duplicate(in: bytes, start: start, end: start + size) {
                bytes.resetBytes(in: extra)
            }
        }
        return bytes
    }

    /// Only inspect the start of an unscrambled video PES. Require both complete, identical AUDs and
    /// the next start code in this packet. Keyframes can have SPS/PPS between the delimiters.
    private static func duplicate(in bytes: Data, start: Int, end: Int) -> Range<Int>? {
        guard bytes[start] == 0x47, bytes[start + 1] & 0xC0 == 0x40,
              bytes[start + 3] & 0xD0 == 0x10 else { return nil }
        var pes = start + 4
        if bytes[start + 3] & 0x20 != 0 { pes += 1 + Int(bytes[pes]) }
        guard pes + 9 <= end, bytes[pes] == 0, bytes[pes + 1] == 0, bytes[pes + 2] == 1,
              bytes[pes + 3] & 0xF0 == 0xE0, bytes[pes + 6] & 0xF0 == 0x80 else { return nil }
        let length = Int(bytes[pes + 4]) << 8 | Int(bytes[pes + 5])
        let limit = length == 0 ? end : min(end, pes + 6 + length)
        func header(at i: Int) -> Int? {
            guard i + 3 < limit, bytes[i] == 0, bytes[i + 1] == 0 else { return nil }
            if bytes[i + 2] == 1 { return i + 3 }
            if i + 4 < limit, bytes[i + 2] == 0, bytes[i + 3] == 1 { return i + 4 }
            return nil
        }
        guard let first = header(at: pes + 9 + Int(bytes[pes + 8])), first + 1 < limit,
              bytes[first] == 9, bytes[first + 1] & 0x1F == 0x10 else { return nil }
        var next = first + 2
        while let nal = header(at: next) {
            if bytes[nal] == 9, nal + 1 < limit, bytes[nal + 1] == bytes[first + 1], header(at: nal + 2) != nil {
                return next..<(nal + 2)
            }
            guard [7, 8].contains(bytes[nal] & 0x1F) else { break }
            next = nal + 1
            while next < limit, header(at: next) == nil { next += 1 }
        }
        return nil
    }
}
