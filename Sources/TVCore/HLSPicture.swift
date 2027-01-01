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
        guard let data = await firstSegmentHead(text, base: address, headers: headers, network: network) else { return nil }
        return transportStreamListsVideo(data) ?? (isPackedAudio(data) ? false : nil)
    }

    /// True when the stream behind `url` is MPEG-TS whose only picture is HEVC: AVPlayer lists no picture for it and
    /// draws none (#292), so it plays only repackaged (`HLSRemux`). Read from the playlist and its first segment's
    /// program map, which takes a playlist and 64 KB, before AVPlayer has its first segment of a slow 4K stream (#6681).
    /// False when it can't tell: a master of several variants (AVPlayer may pick another), encrypted or fragmented
    /// segments, a picture of another codec, an unreachable stream.
    public static func hevcInTransportStream(_ url: URL, headers: [String: String]) async -> Bool {
        await hevcInTransportStream(url, headers: headers, network: HLSRemuxSession.network)
    }

    static func hevcInTransportStream(_ url: URL, headers: [String: String], network: URLSession) async -> Bool {
        await missing(url, headers: headers, network: network) == .picture
    }

    /// What AVPlayer leaves out of a stream without an error.
    public enum Missing: Sendable {
        /// Its only picture is HEVC in MPEG-TS.
        case picture
        /// Its only sound is listed the DVB way, as private data (AC-3 under stream type 0x06): the picture plays silent (#11171).
        case sound
    }

    /// What AVPlayer would leave out of the stream behind `url`, from the same playlist and 64 KB as
    /// `hevcInTransportStream`; nil for nothing, or when it can't tell.
    public static func missing(_ url: URL, headers: [String: String]) async -> Missing? {
        await missing(url, headers: headers, network: HLSRemuxSession.network)
    }

    static func missing(_ url: URL, headers: [String: String], network: URLSession) async -> Missing? {
        guard var (text, address) = try? await playlist(url, headers: headers, network: network) else { return nil }
        if text.contains("#EXT-X-STREAM-INF") {
            let variants = HLS.variants(text, base: address)
            guard variants.count == 1, let read = try? await playlist(variants[0].url, headers: headers, network: network)
            else { return nil }
            // Its sound may be a rendition of its own (EXT-X-MEDIA), which the program map doesn't list.
            let separateSound = text.contains("TYPE=AUDIO")
            (text, address) = read
            guard let data = await firstSegmentHead(text, base: address, headers: headers, network: network) else { return nil }
            return missing(data, separateSound: separateSound)
        }
        guard let data = await firstSegmentHead(text, base: address, headers: headers, network: network) else { return nil }
        return missing(data)
    }

    static func missing(_ data: Data, separateSound: Bool = false) -> Missing? {
        guard let streams = transportStreams(data) else { return nil }
        let video = Set(streams.map(\.type)).intersection(videoStreamTypes)
        if onlyHEVC(video) { return .picture }
        if !video.isEmpty, !separateSound, !streams.contains(where: { soundStreamTypes.contains($0.type) }),
           streams.contains(where: \.isPrivateSound) { return .sound }
        return nil
    }

    /// Whether a program map's picture types are HEVC alone (stream type 0x24).
    static func onlyHEVC(_ types: Set<UInt8>) -> Bool { types == [0x24] }

    /// The first 64 KB of a media playlist's first segment; nil for an unreachable one. An encrypted one is read only
    /// when its playlist cuts segments out of other files with byte ranges (AES-128 MPEG-TS inside images, #7568), where
    /// AVPlayer can't be watched for its frames before it fails: those 64 KB and the key, decrypted on their own (each
    /// AES-CBC block needs only the one before it). Ordinary AES-128 HLS isn't read ahead, as before: nil.
    private static func firstSegmentHead(_ text: String, base address: URL, headers: [String: String], network: URLSession) async -> Data? {
        guard let first = HLSRemux.segments(text, base: address)?.first, first.key == nil || first.range != nil else { return nil }
        let limit = 65_536
        let offset = first.range?.offset ?? 0
        let end = first.range.map { min($0.end, $0.offset + limit) } ?? limit
        var request = URLRequest(url: first.url, timeoutInterval: 10)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await network.httpBytes(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200) else { return nil }
        // A server that ignores the range sends the whole file: the bytes before the segment are passed over.
        var skip = (response as? HTTPURLResponse)?.statusCode == 206 ? 0 : offset
        let whole = (response as? HTTPURLResponse)?.statusCode == 200 && first.range == nil && first.key == nil
        var data = Data()
        do {
            for try await byte in bytes {
                if skip > 0 { skip -= 1; continue }
                data.append(byte)
                guard data.count >= end - offset else { continue }
                // A server that ignored the range goes on sending: its program map may come later than that (#11171).
                guard whole, data.count < 1 << 20 else { break }
                if data.count % limit == 0, transportStreams(data) != nil || data.first != 0x47 { break }
            }
        } catch { if data.isEmpty { return nil } }
        if let key = first.key {
            var keyRequest = URLRequest(url: key.url, timeoutInterval: 10)
            headers.forEach { keyRequest.setValue($1, forHTTPHeaderField: $0) }
            guard let (keyData, keyResponse) = try? await network.data(for: keyRequest),
                  (200..<300).contains((keyResponse as? HTTPURLResponse)?.statusCode ?? 200),
                  let clear = try? HLSRemux.decrypt(data.prefix(data.count / 16 * 16), key: keyData,
                                                    iv: key.iv ?? HLSRemux.iv(first.sequence), padded: false)
            else { return nil }
            data = clear
        }
        return data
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

    /// A playlist's text, read only as far as its first bytes show one: an address that merely names "m3u8" may be a
    /// whole video file, which mustn't be downloaded to find that out.
    private static func playlist(_ url: URL, headers: [String: String], network: URLSession) async throws -> (String, URL) {
        var request = URLRequest(url: url, timeoutInterval: 10)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (bytes, response) = try await network.httpBytes(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200) else { throw TVError.unsupported("not a playlist") }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count == 64, !Transfer.isPlaylist(data) { throw TVError.unsupported("not a playlist") }
            if data.count >= 8 << 20 { throw TVError.unsupported("playlist too long") }
        }
        guard Transfer.isPlaylist(data) else { throw TVError.unsupported("not a playlist") }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    /// MPEG-TS stream types of a picture: MPEG-1/2 video, MPEG-4 part 2, H.264, HEVC, AVS2, VC-1.
    static let videoStreamTypes: Set<UInt8> = [0x01, 0x02, 0x10, 0x1B, 0x24, 0xD2, 0xEA]

    /// Whether the program map in these MPEG-TS bytes lists a picture; nil when they hold no program map. The packets
    /// may follow other bytes (a segment dressed up as an image).
    static func transportStreamListsVideo(_ data: Data) -> Bool? {
        transportStreamVideoTypes(data).map { !$0.isEmpty }
    }

    /// The picture stream types the program map in these MPEG-TS bytes lists (empty for sound alone); nil when they
    /// hold no program map.
    static func transportStreamVideoTypes(_ data: Data) -> Set<UInt8>? {
        transportStreams(data).map { Set($0.map(\.type)).intersection(videoStreamTypes) }
    }

    /// MPEG-TS stream types of sound AVPlayer plays: MPEG audio, AAC, and AC-3 and E-AC-3 as ATSC and Apple list them.
    static let soundStreamTypes: Set<UInt8> = [0x03, 0x04, 0x0F, 0x11, 0x81, 0x87, 0xC1, 0xC2, 0xCF]

    struct TransportStream {
        let type: UInt8
        let descriptors: [UInt8]
        /// AC-3 or E-AC-3 as DVB lists it: private data whose descriptor says what it is.
        var isPrivateSound: Bool {
            guard type == 0x06 else { return false }
            var at = 0
            while at + 2 <= descriptors.count {
                let tag = descriptors[at], end = min(descriptors.count, at + 2 + Int(descriptors[at + 1]))
                if tag == 0x6A || tag == 0x7A { return true }
                if tag == 0x05, ["AC-3", "EAC3"].contains(String(decoding: descriptors[(at + 2)..<end].prefix(4), as: UTF8.self)) { return true }
                at = end
            }
            return false
        }
    }

    /// The streams the program map in these MPEG-TS bytes lists; nil when they hold no program map.
    static func transportStreams(_ data: Data) -> [TransportStream]? {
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
                var streams: [TransportStream] = []
                while entry + 5 <= end {
                    let next = entry + 5 + (Int(packet[entry + 3] & 0x0F) << 8 | Int(packet[entry + 4]))
                    streams.append(TransportStream(type: packet[entry], descriptors: Array(packet[(entry + 5)..<max(entry + 5, min(next, end))])))
                    entry = next
                }
                return streams
            }
        }
        return nil
    }
}
