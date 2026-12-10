import Foundation

/// Whether an HLS stream carries a picture at all, read from what it lists rather than from what AVPlayer shows: an
/// HEVC picture in MPEG-TS is dropped without a word, so AVPlayer lists no video track for it, just as for a radio
/// stream. The player holds the sound back until the picture shows only for a stream that lists one (#3582).
public enum HLSPicture {
    /// True when the stream behind `url` lists a picture: a master playlist's variant with a resolution, else the
    /// program map of its first segment. False for sound alone (an audio-only program map, packed audio); nil when it
    /// can't tell (encrypted, fragmented MP4, unreachable).
    public static func listed(_ url: URL, headers: [String: String]) async -> Bool? {
        let network = HLSRemuxSession.network
        guard var (text, address) = try? await playlist(url, headers: headers, network: network) else { return nil }
        if text.contains("#EXT-X-STREAM-INF") {
            let variants = HLS.variants(text, base: address)
            if variants.contains(where: { ($0.height ?? 0) > 0 }) { return true }
            guard let variant = variants.max(by: { $0.bandwidth < $1.bandwidth }),
                  let read = try? await playlist(variant.url, headers: headers, network: network) else { return nil }
            (text, address) = read
        }
        guard let first = HLSRemux.segments(text, base: address)?.first, first.key == nil else { return nil }
        var request = URLRequest(url: first.url, timeoutInterval: 10)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await network.bytes(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 65536 { break }
            }
        } catch { if data.isEmpty { return nil } }
        return transportStreamListsVideo(data) ?? (isPackedAudio(data) ? false : nil)
    }

    /// Whether a segment's first bytes are packed audio (an HLS radio stream's `.aac` or `.mp3` segments): an ID3 tag,
    /// or an ADTS or MPEG audio frame header, where MPEG-TS would start with its 0x47 sync byte. Sound alone, so it
    /// is known to list no picture: a stream that can't be told apart waits for its picture (#5172), radio mustn't.
    static func isPackedAudio(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(3))
        guard bytes.count == 3 else { return false }
        if bytes == [0x49, 0x44, 0x33] { return true }  // "ID3"
        // Frame sync (11 bits) with a layer: ADTS (layer 00) or MPEG audio. JPEG's 0xFF 0xD8 doesn't match.
        return bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0
    }

    private static func playlist(_ url: URL, headers: [String: String], network: URLSession) async throws -> (String, URL) {
        var request = URLRequest(url: url, timeoutInterval: 10)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await network.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200), Transfer.isPlaylist(data) else {
            throw TVError.unsupported("not a playlist")
        }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    /// MPEG-TS stream types of a picture: MPEG-1/2 video, MPEG-4 part 2, H.264, HEVC, AVS2, VC-1.
    static let videoStreamTypes: Set<UInt8> = [0x01, 0x02, 0x10, 0x1B, 0x24, 0xD2, 0xEA]

    /// Whether the program map in these MPEG-TS bytes lists a picture; nil when they hold no program map. The packets
    /// may follow other bytes (a segment dressed up as an image).
    static func transportStreamListsVideo(_ data: Data) -> Bool? {
        let bytes = [UInt8](data)
        let size = 188
        guard bytes.count >= size * 2,
              let start = (0..<min(8192, bytes.count - size * 2)).first(where: { bytes[$0] == 0x47 && bytes[$0 + size] == 0x47 })
        else { return nil }
        var maps: Set<Int> = []
        var offset = start
        while offset + size <= bytes.count {
            let packet = Array(bytes[offset..<(offset + size)])
            offset += size
            guard packet[0] == 0x47, packet[1] & 0x40 != 0 else { continue }
            let pid = Int(packet[1] & 0x1F) << 8 | Int(packet[2])
            guard pid == 0 || maps.contains(pid) else { continue }
            var at = 4
            switch (packet[3] >> 4) & 0x3 {
            case 1: break
            case 3: at += 1 + Int(packet[4])
            default: continue
            }
            guard at < size else { continue }
            at += 1 + Int(packet[at])
            guard at + 8 <= size else { continue }
            let length = Int(packet[at + 1] & 0x0F) << 8 | Int(packet[at + 2])
            let end = min(size, at + 3 + length - 4)
            if pid == 0, packet[at] == 0x00 {
                var entry = at + 8
                while entry + 4 <= end {
                    let program = Int(packet[entry]) << 8 | Int(packet[entry + 1])
                    if program != 0 { maps.insert(Int(packet[entry + 2] & 0x1F) << 8 | Int(packet[entry + 3])) }
                    entry += 4
                }
            } else if packet[at] == 0x02, at + 12 <= size {
                var entry = at + 12 + (Int(packet[at + 10] & 0x0F) << 8 | Int(packet[at + 11]))
                var video = false
                while entry + 5 <= end {
                    if videoStreamTypes.contains(packet[entry]) { video = true }
                    entry += 5 + (Int(packet[entry + 3] & 0x0F) << 8 | Int(packet[entry + 4]))
                }
                return video
            }
        }
        return nil
    }
}
