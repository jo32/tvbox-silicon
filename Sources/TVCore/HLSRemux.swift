import Foundation
import CommonCrypto
import TVMedia

/// HLS whose MPEG-TS segments carry HEVC. AVPlayer plays their sound and drops the picture without an error (HLS
/// carries HEVC only in fragmented MP4), so such a stream opens again here (#292). Each segment is repackaged on its
/// own into fragmented MP4 when AVPlayer asks for it, video and audio copied as they are, and served from the
/// repackager's loopback server under the playlist's own durations and discontinuities. AES-128 keys are applied
/// here. A live stream's playlist is read again as AVPlayer reloads the repackaged one, which then lists the same
/// segments (an IPTV channel in 4K, #361). An HDR picture is tone mapped to SDR on a device that doesn't show HDR
/// now, as a repackaged file's is: AVPlayer refuses its HDR variant there (#345). Sound AVPlayer can't decode in
/// MPEG-TS, the MPEG-1 Layer II of many IPTV channels, is converted to AAC, the picture copied: such a stream fails
/// at once ('fmt?') and opens again here.
public enum HLSRemux {
    /// Opens the stream behind `url` (a master or media playlist) and returns the address of its repackaged master
    /// playlist. Throws when its first segment isn't MPEG-TS carrying HEVC or sound to convert, or the playlist is one
    /// this doesn't handle.
    public static func open(_ url: URL, headers: [String: String]) async throws -> URL {
        try await open(url, headers: headers, network: HLSRemuxSession.network, device: RemuxSession.device())
    }

    static func open(_ url: URL, headers: [String: String], network: URLSession, device: RemuxPlan.Device = .init()) async throws -> URL {
        let session = try await HLSRemuxSession.make(url, headers: headers, network: network, device: device)
        RemuxStore.shared.add(session)
        do {
            let base = try await RemuxServer.shared.base()
            return base.appending(path: "\(session.id)/master.m3u8")
        } catch {
            RemuxStore.shared.remove(session.id)?.close()
            throw error
        }
    }

    /// Whether `url` is a master playlist of VP9 alone (`convertedVariant`), which `open` plays with its picture
    /// converted. Reads at most the first 512 KB, and only of a playlist: any other link answers false at once.
    public static func convertsPicture(_ url: URL, headers: [String: String]) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 8)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        guard let (bytes, response) = try? await HLSRemuxSession.network.httpBytes(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200) else { return false }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count == 64, !Transfer.isPlaylist(data) { return false }
                if data.count >= 512 * 1024 { break }
            }
        } catch { return false }
        guard Transfer.isPlaylist(data) else { return false }
        return convertedVariant(String(decoding: data, as: UTF8.self), base: response.url ?? url) != nil
    }

    struct Segment: Equatable {
        struct Key: Equatable { var url: URL; var iv: Data? }
        struct ByteRange: Equatable {
            var offset: Int
            var length: Int
            var end: Int { offset + length }
        }
        var url: URL
        var duration: Double
        var key: Key?
        var range: ByteRange?
        /// Its media sequence number, the IV of a key that names none.
        var sequence: Int
        /// The segment begins a discontinuity (not counted before the first one).
        var discontinuity: Bool
        /// The initialization section (EXT-X-MAP) a fragmented MP4 segment follows.
        var initialization: URL? = nil
    }

    /// A media playlist's segments; nil for one this doesn't handle: a key other than AES-128, or
    /// fragmented MP4 unless `fragmented` (a picture converted, `convertsPicture`).
    static func segments(_ text: String, base: URL, fragmented: Bool = false) -> [Segment]? {
        var result: [Segment] = []
        var sequence = 0, duration: Double?, key: Segment.Key?, range: (length: Int, offset: Int?)?, lastRange: (url: URL, end: Int)?, discontinuity = false, initialization: URL?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXTINF:") {
                duration = boundedDuration(Double(line.dropFirst("#EXTINF:".count).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)))
            } else if line == "#EXT-X-DISCONTINUITY" {
                discontinuity = true
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let fields = HLS.attributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                switch fields["METHOD"] {
                case nil, "NONE": key = nil
                case "AES-128":
                    guard let uri = fields["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
                    key = Segment.Key(url: url, iv: fields["IV"].flatMap(Self.hex))
                default: return nil
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let fields = HLS.attributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                guard fragmented, fields["BYTERANGE"] == nil, let uri = fields["URI"],
                      let url = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
                initialization = url
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                guard let parsed = Self.byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count))) else { return nil }
                range = parsed
            } else if !line.hasPrefix("#") {
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { return nil }
                let byteRange: Segment.ByteRange?
                if let pending = range {
                    let offset = pending.offset ?? (lastRange?.url == url ? lastRange?.end : nil)
                    guard let offset, offset >= 0, pending.length > 0, offset <= Int.max - pending.length else { return nil }
                    byteRange = Segment.ByteRange(offset: offset, length: pending.length)
                    lastRange = (url, byteRange!.end)
                } else {
                    byteRange = nil
                }
                result.append(Segment(url: url, duration: duration ?? 0, key: key, range: byteRange,
                                      sequence: sequence + result.count, discontinuity: discontinuity && !result.isEmpty,
                                      initialization: initialization))
                duration = nil; discontinuity = false
                range = nil
            }
        }
        return result.isEmpty ? nil : result
    }

    /// A byte range's length and optional explicit offset (`length[@offset]`).
    private static func byteRange(_ text: String) -> (length: Int, offset: Int?)? {
        let fields = text.trimmingCharacters(in: .whitespaces).split(separator: "@", omittingEmptySubsequences: false)
        guard fields.count <= 2, let length = Int(fields[0]), length > 0,
              fields.count == 1 || (!fields[1].isEmpty && Int(fields[1]) != nil) else { return nil }
        return (length, fields.count == 2 ? Int(fields[1]) : nil)
    }

    /// Keep the sanitizer's supported duration range. Unusable EXTINF values follow the existing
    /// missing-duration fallback (zero), without dropping a segment or shifting its media sequence.
    private static func boundedDuration(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (0...86_400).contains(value) else { return nil }
        return value
    }

    private static func wholeDuration(_ value: Double) -> Int? {
        boundedDuration(value).flatMap { Int(exactly: $0.rounded(.up)) }
    }

    /// The longest segment, rounded up, for both initial and refreshed media playlists.
    static func segmentTargetDuration(_ segments: [Segment]) -> Int? {
        segments.map(\.duration).max().flatMap(wholeDuration)
    }

    /// A playlist's EXT-X-TARGETDURATION, in whole seconds.
    static func targetDuration(_ text: String) -> Int? {
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("#EXT-X-TARGETDURATION:") else { continue }
            return Double(line.dropFirst("#EXT-X-TARGETDURATION:".count).trimmingCharacters(in: .whitespaces)).flatMap(wholeDuration)
        }
        return nil
    }

    /// A master playlist's variant that plays only with its picture converted, and its sound.
    struct ConvertedVariant: Equatable {
        var url: URL
        var bandwidth: Int
        /// The variant's sound codecs (`mp4a.40.2`), for the repackaged master's CODECS.
        var soundCodecs: [String]
        /// The sound renditions of its group, in group `audio`, their addresses absolute: they play from the source.
        var renditions: [String]
    }

    /// Picture codecs as HLS names them; any other codec a variant lists is its sound's.
    static let pictureCodecs: Set<String> = ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "vp09", "vp08", "av01", "dav1"]

    /// The variant to convert when every variant of the master playlist `text` names a VP9 picture, which AVPlayer
    /// doesn't decode in HLS: YouTube's 1440p and 4K are VP9 alone, their sound a separate rendition. The one with the
    /// highest bandwidth. Nil when any variant is one AVPlayer plays, or names no codecs.
    static func convertedVariant(_ text: String, base: URL) -> ConvertedVariant? {
        var variants: [(fields: [String: String], url: URL)] = []
        var media: [[String: String]] = []
        var pending: [String: String]?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF:") { pending = HLS.attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count))) }
            else if line.hasPrefix("#EXT-X-MEDIA:") { media.append(HLS.attributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))) }
            else if let fields = pending, !line.isEmpty, !line.hasPrefix("#") {
                if let url = URL(string: line, relativeTo: base)?.absoluteURL { variants.append((fields, url)) }
                pending = nil
            }
        }
        func codecs(_ fields: [String: String]) -> [String] {
            (fields["CODECS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func isPicture(_ codec: String) -> Bool { pictureCodecs.contains(String(codec.prefix(4)).lowercased()) }
        let converts = !variants.isEmpty && variants.allSatisfy { variant in
            let pictures = codecs(variant.fields).filter(isPicture)
            return !pictures.isEmpty && pictures.allSatisfy { $0.lowercased().hasPrefix("vp09") }
        }
        guard converts, let best = variants.max(by: { Int($0.fields["BANDWIDTH"] ?? "") ?? 0 < Int($1.fields["BANDWIDTH"] ?? "") ?? 0 }) else {
            return nil
        }
        var renditions: [String] = []
        if let group = best.fields["AUDIO"] {
            for fields in media where fields["TYPE"] == "AUDIO" && fields["GROUP-ID"] == group {
                guard let uri = fields["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL else { continue }
                var attributes = ["TYPE=AUDIO", "GROUP-ID=\"audio\""]
                for key in ["NAME", "LANGUAGE", "ASSOC-LANGUAGE", "CHANNELS", "CHARACTERISTICS"] {
                    if let value = fields[key] { attributes.append("\(key)=\"\(value)\"") }
                }
                for key in ["DEFAULT", "AUTOSELECT"] { if let value = fields[key] { attributes.append("\(key)=\(value)") } }
                attributes.append("URI=\"\(url.absoluteString)\"")
                renditions.append("#EXT-X-MEDIA:" + attributes.joined(separator: ","))
            }
        }
        return ConvertedVariant(url: best.url, bandwidth: Int(best.fields["BANDWIDTH"] ?? "") ?? 0,
                                soundCodecs: codecs(best.fields).filter { !isPicture($0) }, renditions: renditions)
    }

    /// The bytes of an IV attribute (`0x` and 32 hex digits).
    static func hex(_ text: String) -> Data? {
        var digits = Substring(text)
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") { digits = digits.dropFirst(2) }
        guard !digits.isEmpty, digits.count <= 32 else { return nil }
        let padded = String(repeating: "0", count: 32 - digits.count) + digits
        var bytes: [UInt8] = []
        var index = padded.startIndex
        while index < padded.endIndex {
            let next = padded.index(index, offsetBy: 2)
            guard let byte = UInt8(padded[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    /// The IV of a segment whose key names none: its media sequence number, big-endian.
    static func iv(_ sequence: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        var value = UInt64(max(sequence, 0))
        for index in (8..<16).reversed() { bytes[index] = UInt8(value & 0xFF); value >>= 8 }
        return Data(bytes)
    }

    /// `padded` false decrypts the start of a segment alone (whole blocks), which ends without the PKCS7 padding.
    static func decrypt(_ data: Data, key: Data, iv: Data, padded: Bool = true) throws -> Data {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { throw TVError.unsupported("AES-128 key") }
        var output = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { bytes in
                key.withUnsafeBytes { key in
                    iv.withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(padded ? kCCOptionPKCS7Padding : 0),
                                key.baseAddress, kCCKeySizeAES128, iv.baseAddress, bytes.baseAddress, data.count,
                                out.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw TVError.unsupported("AES-128 decryption failed") }
        return output.prefix(moved)
    }

    /// One segment repackaged: each track's initialization segment and fragments (0 video, 1 audio).
    struct Output: Sendable {
        var format = ""
        /// The source's picture codec, and the one the segments carry (`hevc` or `h264` once tone mapped).
        var video = "", picture = "", toneMapped = false
        var audio: String?, audioProfile = 0
        /// The source's sound is converted to AAC: Apple devices don't decode it (MP2, MP3, DTS, ...).
        var audioConverted = false
        /// The source's picture is interlaced and made progressive (`RemuxPlan.Device.deinterlace`).
        var deinterlaced = false
        var width = 0, height = 0, transfer = 0
        var bytes = 0
        var initializations: [Int: Data] = [:]
        var media: [Int: Data] = [:]
    }

    static let unreadableAudioMessage = "no usable audio configuration in live segment"

    /// Whether `repackage` refused a segment for `requireSourceAudio`.
    static func unreadableAudio(_ error: Error) -> Bool {
        if case TVError.unsupported(let message) = error { return message == unreadableAudioMessage }
        return false
    }

    /// Repackages one segment's bytes: the picture (H.264 or HEVC) and the first audio, copied when Apple devices
    /// decode it, else converted (`RemuxPlan.videoTrack`): 4:2:2 or deeper-than-10-bit HEVC is re-encoded to 4:2:0
    /// Main10, so an iPhone that lists the track but shows no picture gets one. An HDR picture is tone mapped to SDR
    /// when `device` shows no HDR. Times stay the segment's own, so segments line up as they did, `offset` later.
    /// With `vp9BitRate` a VP9 picture is taken too and converted, to HEVC where the device encodes it, at about that
    /// rate at most (0: as `RemuxPlan.videoBitRate` has it).
    static func repackage(_ data: Data, device: RemuxPlan.Device = .init(), requireSourceAudio: Bool = false,
                          audioNotBefore: Int64? = nil, audioNotBeforeTS: Int64? = nil, offset: Int64 = RemuxSession.offset,
                          vp9BitRate: Int? = nil) throws -> Output {
        RemuxSession.installLog()
        let memory = MemoryMedia(data)
        let context = Unmanaged.passUnretained(memory).toOpaque()
        var error = [CChar](repeating: 0, count: 256)
        guard let input = tvm_open(context, memoryRead, memoryInterrupted, Int64(data.count), &error, Int32(error.count)) else {
            throw TVError.unsupported(message(error))
        }
        defer { tvm_close(input) }
        var output = Output(format: String(cString: tvm_format(input)), bytes: data.count)
        var video: TVMTrack?, audio: TVMTrack?
        var hasSourceAudio = false
        for index in 0..<tvm_stream_count(input) {
            var raw = TVMStream()
            guard tvm_stream(input, index, &raw) == 0 else { continue }
            let codec = withUnsafeBytes(of: raw.codec) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let picture = ["h264", "hevc"].contains(codec) || codec == "vp9" && vp9BitRate != nil
            if raw.kind == Int32(TVMKindVideo), video == nil, raw.width > 0, picture {
                let stream = RemuxSession.stream(raw, index: Int(index))
                var track = RemuxPlan.videoTrack(stream, device: device)
                if codec == "vp9", let vp9BitRate {
                    if !track.toneMap, device.hevc, device.hevcEncoder { track.mode = .hevc }
                    var sized = stream
                    if track.width > 0 { (sized.width, sized.height) = (track.width, track.height) }
                    track.bitRate = RemuxPlan.videoBitRate(sized, hevc: track.mode == .hevc)
                    if vp9BitRate > 0 { track.bitRate = min(track.bitRate, max(1_500_000, vp9BitRate * 6 / 5)) }
                }
                // Interlaced H.264 (CCTV's 1080i) is converted, deinterlaced, where AVPlayer would show it woven.
                let deinterlace = device.deinterlace && stream.interlaced && codec == "h264" && track.mode == .copy
                if deinterlace {
                    track.mode = .h264
                    track.bitRate = RemuxPlan.videoBitRate(stream, hevc: false)
                }
                video = TVMTrack(stream: index, mode: track.mode.rawValue, bitRate: Int32(track.bitRate), channels: 0,
                                 dolbyVision: Int32(TVMDolbyVisionDrop), toneMap: track.toneMap ? 1 : 0,
                                 width: Int32(track.width), height: Int32(track.height), deinterlace: deinterlace ? 1 : 0)
                output.deinterlaced = deinterlace
                output.video = codec
                output.picture = track.mode == .copy ? codec : track.mode == .hevc ? "hevc" : "h264"
                output.toneMapped = track.toneMap
                output.width = track.width > 0 ? track.width : Int(raw.width)
                output.height = track.height > 0 ? track.height : Int(raw.height)
                // BT.709 once tone mapped.
                output.transfer = track.toneMap ? 1 : Int(raw.colorTransfer)
            } else if raw.kind == Int32(TVMKindAudio) {
                hasSourceAudio = true
                guard audio == nil, raw.channels > 0, !requireSourceAudio || raw.sampleRate > 0 else { continue }
                let copy = ["aac", "ac3", "eac3"].contains(codec)
                audio = TVMTrack(stream: index, mode: Int32(copy ? TVMModeCopy : TVMModeAAC), bitRate: 192_000,
                                 channels: raw.channels >= 6 && RemuxPlan.surroundAAC ? 6 : raw.channels == 1 ? 1 : 2, dolbyVision: 0, toneMap: 0, width: 0, height: 0,
                                 deinterlace: 0)
                output.audio = copy ? codec : "aac"
                output.audioConverted = !copy
                output.audioProfile = copy ? Int(raw.profile) : 1
            }
        }
        guard let video else { throw TVError.unsupported("no H.264 or HEVC picture in \(output.format)\(vp9BitRate == nil ? "" : " or VP9")") }
        if requireSourceAudio, hasSourceAudio, audio == nil {
            throw TVError.unsupported(unreadableAudioMessage)
        }
        var tracks = [video] + (audio.map { [$0] } ?? [])
        guard let cursor = tvm_cursor_create(input, &tracks, Int32(tracks.count), offset) else {
            throw TVError.unsupported("remux cursor")
        }
        defer { tvm_cursor_free(cursor) }
        if audioNotBeforeTS != nil, tvm_has_start_time(input) == 0 {
            throw TVError.unsupported("no transport stream start time for audio alignment")
        }
        if let floor = audioNotBeforeTS.map({ tsTimestamp($0, near: tvm_start_time(input)) }) ?? audioNotBefore {
            tvm_cursor_audio_not_before(cursor, floor)
        }
        for track in tracks.indices {
            guard tvm_cursor_init(cursor, Int32(track), context, memoryWrite, &error, Int32(error.count)) >= 0 else {
                throw TVError.unsupported("track \(track): \(message(error))")
            }
            output.initializations[track] = memory.take(track)
        }
        let active = [UInt8](repeating: 1, count: tracks.count)
        let status = active.withUnsafeBufferPointer { active in
            tvm_cursor_segment(cursor, tvm_start_time(input), -1, active.baseAddress, context, memoryWrite, nil, &error, Int32(error.count))
        }
        guard status >= 0 else { throw TVError.unsupported("segment: \(message(error))") }
        for track in tracks.indices { output.media[track] = memory.take(track) }
        return output
    }

    private static func message(_ error: [CChar]) -> String {
        String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Map a 33-bit MPEG-TS PTS onto FFmpeg's timestamp cycle and its nearest-microsecond rounding.
    static func tsTimestamp(_ pts: Int64, near reference: Int64) -> Int64 {
        let period: Int64 = 1 << 33
        let referenceTicks = reference * 90_000 / 1_000_000
        var ticks = pts + ((referenceTicks - pts) / period) * period
        if ticks - referenceTicks > period / 2 { ticks -= period }
        if referenceTicks - ticks > period / 2 { ticks += period }
        let scaled = ticks * 1_000_000
        return scaled >= 0 ? (scaled + 45_000) / 90_000 : -((-scaled + 45_000) / 90_000)
    }
}

/// One HLS stream played through `HLSRemux`. Segments are made as AVPlayer asks for them, the next one ahead (a live
/// stream's as soon as they're listed), and the last few are kept for both tracks' requests. A segment is named by its position: its place in a VOD
/// playlist, or in the order a live one listed it, so a live stream's names stay put as its playlist moves on.
final class HLSRemuxSession: SegmentedStream, @unchecked Sendable {
    static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    static let kept = 6
    /// A live stream's segments are made as soon as its playlist lists them, four at a time, the earliest first, and
    /// stay listed a few more after the source drops them, and while AVPlayer still plays them: IPTV servers often
    /// send each connection slower than the stream plays (a 4 s CCTV segment took 16 s), which several at once keep
    /// up with, further behind the live edge.
    static let liveKept = 12
    static let liveBehind = 3
    static let liveLongest = 30
    static let liveFetches = 4
    /// Converted 4K segments are large (about 20 MB for 5 s): fewer are kept.
    static let convertedKept = 3

    let id = UUID().uuidString.lowercased()
    /// The playlist has no end: it is read again as AVPlayer reloads the repackaged one (#361).
    let live: Bool
    /// Whether HDR plays here (`RemuxSession.device`), decided once so that every segment matches the first.
    let device: RemuxPlan.Device
    /// The variant whose VP9 picture is converted, its sound played from the source (`HLSRemux.convertedVariant`).
    let converted: HLSRemux.ConvertedVariant?
    /// The picture is HDR, copied as it is.
    private(set) var copiesHDR = false
    private(set) var master = ""
    private(set) var masterWithoutHLG: String?
    /// The media playlist, read again while the stream is live.
    private let source: URL
    private let headers: [String: String]
    private let network: URLSession
    private let lock = NSLock()
    /// The segments the playlist lists now, the first at position `first`.
    private var listed: [HLSRemux.Segment]
    private var first = 0
    /// For each listed segment, the position of the one beginning its discontinuity, which names its
    /// initialization segment.
    private var runs: [Int]
    /// Discontinuities that left a live playlist (its EXT-X-DISCONTINUITY-SEQUENCE).
    private var discontinuities = 0
    /// Each listed discontinuity's initialization segments by track, kept so that a live one's outlast its segments.
    private var initializations: [Int: [Int: Data]] = [:]
    private var tracks = [0]
    private var target: Int
    private var refreshed = Date()
    private var refreshing: Task<Void, Never>?
    private var made: [Int: Task<HLSRemux.Output, Error>] = [:]
    private var order: [Int] = []
    private var keys: [URL: Task<Data, Error>] = [:]
    private var closed = false
    /// The segment AVPlayer asked for last (its picture), kept listed while a slow server holds it far behind.
    private var playing: Int?
    private let gate = FetchGate(limit: liveFetches)
    /// Converting keeps the CPU and the media engine busy for seconds a segment: one at a time, the earliest first,
    /// which also holds half the memory two at once would.
    private let conversions = FetchGate(limit: 1)

    private init(segments: [HLSRemux.Segment], source: URL, live: Bool, target: Int, headers: [String: String],
                 network: URLSession, device: RemuxPlan.Device, converted: HLSRemux.ConvertedVariant? = nil) {
        listed = segments; runs = Self.runs(segments, start: 0, run: 0)
        self.source = source; self.live = live; self.target = target
        self.headers = headers; self.network = network; self.device = device; self.converted = converted
    }

    /// Reads the playlist (the variant with the highest bandwidth of a master one) and repackages one segment, which
    /// must be MPEG-TS carrying HEVC or sound to convert: a VOD stream's first, a live one's newest. A master whose
    /// every variant is VP9 has that variant's fragmented MP4 picture converted instead (`HLSRemux.convertedVariant`).
    static func make(_ url: URL, headers: [String: String], network: URLSession, device: RemuxPlan.Device) async throws -> HLSRemuxSession {
        let began = Date()
        var source = url
        var (text, address) = try await playlist(url, headers: headers, network: network)
        var variants = 1
        var converted: HLSRemux.ConvertedVariant?
        if text.contains("#EXT-X-STREAM-INF") {
            let listed = HLS.variants(text, base: address)
            variants = listed.count
            converted = HLSRemux.convertedVariant(text, base: address)
            guard let variant = converted?.url ?? listed.max(by: { $0.bandwidth < $1.bandwidth })?.url else {
                throw TVError.unsupported("no variant")
            }
            source = variant
            (text, address) = try await playlist(source, headers: headers, network: network)
        }
        guard let segments = HLSRemux.segments(text, base: address, fragmented: converted != nil) else {
            throw TVError.unsupported("playlist not repackaged")
        }
        let live = !text.contains("#EXT-X-ENDLIST")
        let target = max(1, HLSRemux.targetDuration(text) ?? 0, HLSRemux.segmentTargetDuration(segments) ?? 1)
        let session = HLSRemuxSession(segments: segments, source: source, live: live, target: target, headers: headers,
                                      network: network, device: device, converted: converted)
        let probe = live ? segments.count - 1 : 0
        if live {
            // Those AVPlayer starts with, three target durations from the end, beside the probe.
            session.lock.withLock { for position in max(0, segments.count - Self.liveFetches)..<probe { _ = try? session.start(position) } }
        }
        let first: HLSRemux.Output
        do { first = try await session.output(probe) } catch { session.close(); throw error }
        let repackages = converted != nil ? first.video == "vp9"
            : first.format == "mpegts" && (first.video == "hevc" || first.audioConverted || first.deinterlaced)
        guard repackages else {
            session.close()
            throw TVError.unsupported("nothing to repackage in \(first.format): \(first.video) \(first.audio ?? "-")")
        }
        session.describe(first, at: probe)
        // AVPlayer first sees the playlist made so far: read again now, it would list segments that came out while
        // these were fetched, and start with one of them, not yet made (57 s to the picture from a slow server).
        session.lock.withLock { session.refreshed = Date() }
        // The codecs name the picture's profile and level, which tells a picture a device can't decode (#2737).
        Diagnostics.shared.record(.info, "remux", "hls open host=\(address.host() ?? "-") segments=\(segments.count) live=\(live) audio=\(first.audio ?? "-") size=\(first.width)x\(first.height) transfer=\(first.transfer) hdr=\(device.hdr) sdr=\(first.toneMapped) converted=\(converted != nil ? first.video + ">" + first.picture : "-") deinterlaced=\(first.deinterlaced) discontinuities=\(segments.filter(\.discontinuity).count) codecs=\(session.codecs(first) ?? "-") variants=\(variants) bytes=\(first.bytes)/\(String(format: "%.1f", segments[probe].duration))s ms=\(Int(Date().timeIntervalSince(began) * 1000))")
        return session
    }

    /// The playlist's text, and the address it came from after redirects, which its relative addresses follow.
    private static func playlist(_ url: URL, headers: [String: String], network: URLSession) async throws -> (String, URL) {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await network.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw TVError.http(status) }
        guard Transfer.isPlaylist(data) else { throw TVError.unsupported("not a playlist") }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    /// The master playlist, from the segment at `position`, whose initialization segments are kept for its discontinuity.
    private func describe(_ first: HLSRemux.Output, at position: Int) {
        let audio = first.media[1] != nil
        copiesHDR = first.transfer == 16 || first.transfer == 18
        let (seconds, discontinuous) = lock.withLock { () -> (Double, Bool) in
            tracks = audio ? [0, 1] : [0]
            initializations[runs[position - self.first]] = first.initializations
            return (listed[position - self.first].duration, listed.contains(where: \.discontinuity))
        }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7"]
        // A converted picture's sound plays from the source, as its own renditions.
        let renditions = audio ? [] : converted?.renditions ?? []
        if audio {
            lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"1.m3u8\"")
        }
        lines += renditions
        var attributes = ["BANDWIDTH=\(Self.bandwidth(bytes: first.bytes, seconds: seconds, width: first.width, height: first.height))"]
        // Codecs are named only when one picture runs throughout: an inserted advert can bring another.
        if !discontinuous, let codecs = codecs(first) {
            let sound = renditions.isEmpty ? [] : converted?.soundCodecs ?? []
            attributes.append("CODECS=\"\(([codecs] + sound).joined(separator: ","))\"")
        }
        if first.width > 0 { attributes.append("RESOLUTION=\(first.width)x\(first.height)") }
        if first.transfer == 16 || first.transfer == 18 { attributes.append("VIDEO-RANGE=\(first.transfer == 16 ? "PQ" : "HLG")") }
        if audio || !renditions.isEmpty { attributes.append("AUDIO=\"audio\"") }
        lines.append("#EXT-X-STREAM-INF:" + attributes.joined(separator: ","))
        lines.append("0.m3u8")
        master = lines.joined(separator: "\n") + "\n"
        if first.transfer == 18, first.picture == "hevc" {
            masterWithoutHLG = master.replacingOccurrences(of: ",VIDEO-RANGE=HLG", with: "")
        }
    }

    /// The bits a second the variant declares. One segment says little: a 4K episode's first ten seconds (titles over a
    /// still picture) came to 1.2 Mbps and its later segments to 17 (#3509). AVPlayer rejects segments that far over the
    /// declared rate ("Segment exceeds specified bandwidth for variant"), stalls and fetches them again, and the picture
    /// stopped and started over and over. The local playlist needs enough headroom for later 4K peaks as well.
    static func bandwidth(bytes: Int, seconds: Double, width: Int, height: Int) -> Int {
        let floor = width >= 3840 || height >= 2160 ? 100_000_000 : width * height * 3
        // Tiny but positive EXTINF values can still overflow the estimated bit rate.
        guard seconds > 0, let rate = Int(exactly: (Double(bytes) * 8 / seconds * 1.5).rounded(.towardZero)) else {
            return max(8_000_000, floor)
        }
        return max(rate, floor)
    }

    private func codecs(_ first: HLSRemux.Output) -> String? {
        guard let initialization = first.initializations[0] else { return nil }
        let video = first.picture == "hevc" ? RemuxPlan.box("hvcC", in: initialization).flatMap { RemuxPlan.hevcCodec($0) }
            : RemuxPlan.box("avcC", in: initialization).flatMap(RemuxPlan.avcCodec)
        guard let video else { return nil }
        guard let audio = first.audio else { return video }
        let name: String? = switch audio {
        case "aac": first.audioProfile == 4 ? "mp4a.40.5" : first.audioProfile == 28 ? "mp4a.40.29" : "mp4a.40.2"
        case "ac3": "ac-3"
        case "eac3": "ec-3"
        default: nil
        }
        return name.map { "\(video),\($0)" }
    }

    /// A track's media playlist: the source's durations and discontinuities, each discontinuity with its own
    /// initialization segment (an inserted advert can differ in size or codec). A live one is read again first.
    func playlist(_ track: Int) async -> String? {
        if live { await refresh() }
        return lock.withLock { () -> String? in
            guard tracks.contains(track) else { return nil }
            var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-MEDIA-SEQUENCE:\(first)"]
            lines.append(live ? "#EXT-X-DISCONTINUITY-SEQUENCE:\(discontinuities)" : "#EXT-X-PLAYLIST-TYPE:VOD")
            for (offset, segment) in listed.enumerated() {
                if segment.discontinuity { lines.append("#EXT-X-DISCONTINUITY") }
                if offset == 0 || segment.discontinuity { lines.append("#EXT-X-MAP:URI=\"\(track)-\(runs[offset]).mp4\"") }
                lines.append(String(format: "#EXTINF:%.6f,", segment.duration))
                lines.append("\(track)-\(first + offset).m4s")
            }
            if !live { lines.append("#EXT-X-ENDLIST") }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    /// Reads a live playlist again, at most twice a target duration, while AVPlayer reloads the repackaged one.
    private func refresh() async {
        let task: Task<Void, Never>? = lock.withLock {
            if let refreshing { return refreshing }
            guard !closed, Date().timeIntervalSince(refreshed) >= Double(target) / 2 else { return nil }
            let task = Task { [self] in
                do {
                    let (text, address) = try await Self.playlist(source, headers: headers, network: network)
                    if let segments = HLSRemux.segments(text, base: address) { lock.withLock { list(segments) } }
                } catch {
                    Diagnostics.shared.record(.debug, "remux", "hls playlist \(Diagnostics.describe(error))")
                }
                lock.withLock { refreshed = Date(); refreshing = nil }
            }
            refreshing = task
            return task
        }
        await task?.value
    }

    /// Lists a live playlist read again: its segments after the last one listed join (after a gap, or a count
    /// that began again, with a discontinuity), and as many old ones leave as keep the source's length. Called
    /// with the lock held.
    private func list(_ fresh: [HLSRemux.Segment]) {
        guard let last = listed.last, let oldest = listed.first, let newest = fresh.last else { return }
        var added = newest.sequence < oldest.sequence ? fresh : fresh.filter { $0.sequence > last.sequence }
        if let next = added.first, next.sequence != last.sequence + 1 { added[0].discontinuity = true }
        let start = first + listed.count
        listed += added
        runs += Self.runs(added, start: start, run: runs.last ?? start)
        var drop = max(0, listed.count - fresh.count - Self.liveBehind)
        if let playing { drop = min(drop, max(0, playing - 1 - first)) }
        drop = max(drop, listed.count - Self.liveLongest)
        if drop > 0 {
            discontinuities += listed.prefix(drop).filter(\.discontinuity).count
            listed.removeFirst(drop); runs.removeFirst(drop); first += drop
            let current = Set(runs)
            initializations = initializations.filter { current.contains($0.key) }
        }
        if let longest = HLSRemux.segmentTargetDuration(added) { target = max(target, longest) }
        let end = first + listed.count
        for position in end - added.count..<end { _ = try? self.start(position) }
    }

    /// The position of the segment beginning each one's discontinuity: `run` until one of them begins another.
    private static func runs(_ segments: [HLSRemux.Segment], start: Int, run: Int) -> [Int] {
        var run = run
        return segments.indices.map { index in
            if segments[index].discontinuity { run = start + index }
            return run
        }
    }

    func close() {
        let running: [Task<HLSRemux.Output, Error>] = lock.withLock {
            closed = true
            refreshing?.cancel()
            gate.drain()
            conversions.drain()
            defer { made = [:]; order = []; keys = [:] }
            return Array(made.values)
        }
        running.forEach { $0.cancel() }
    }

    /// The initialization segment of `track` for the discontinuity that begins at segment `index`: any of its
    /// segments' (they match), kept once made.
    func initialization(track: Int, index: Int) async throws -> Data {
        let (cached, member) = lock.withLock { () -> ([Int: Data]?, Int?) in
            if let cached = initializations[index] { return (cached, nil) }
            let members = runs.indices.filter { runs[$0] == index }.map { first + $0 }
            return (nil, members.first { made[$0] != nil } ?? members.first)
        }
        var outputs = cached
        if outputs == nil {
            guard let member else { throw TVError.unsupported("no such initialization") }
            let fresh = try await output(member).initializations
            lock.withLock { if runs.contains(index) { initializations[index] = fresh } }
            outputs = fresh
        }
        guard let data = outputs?[track] else { throw TVError.unsupported("segment \(index) has no track \(track)") }
        return data
    }

    func segment(track: Int, index: Int) async throws -> Data {
        lock.withLock {
            if track == 0 { playing = index }
            if !closed, segment(at: index + 1) != nil { _ = try? start(index + 1) }
        }
        guard let data = try await output(index).media[track] else { throw TVError.unsupported("segment \(index) has no track \(track)") }
        return data
    }

    func output(_ index: Int) async throws -> HLSRemux.Output {
        let task = try lock.withLock { () throws -> Task<HLSRemux.Output, Error> in
            if closed { throw CancellationError() }
            return try start(index)
        }
        return try await task.value
    }

    /// The listed segment at `position`. Called with the lock held.
    private func segment(at position: Int) -> HLSRemux.Segment? {
        listed.indices.contains(position - first) ? listed[position - first] : nil
    }

    /// The segment's repackaging, started now unless it already is. Called with the lock held.
    private func start(_ index: Int) throws -> Task<HLSRemux.Output, Error> {
        order.removeAll { $0 == index }
        if let task = made[index] { order.append(index); return task }
        guard let segment = segment(at: index) else { throw TVError.unsupported("no such segment") }
        order.append(index)
        let task = Task { [self] in
            do { return try await make(segment, at: index) }
            catch {
                // Made again when AVPlayer asks again.
                lock.withLock { _ = made.removeValue(forKey: index); order.removeAll { $0 == index } }
                if !(error is CancellationError) { Diagnostics.shared.failure("remux", "hls segment=\(index)", error) }
                throw error
            }
        }
        made[index] = task
        let kept = converted != nil ? Self.convertedKept : live ? Self.liveKept : Self.kept
        while order.count > kept { made.removeValue(forKey: order.removeFirst()) }
        return task
    }

    private func make(_ segment: HLSRemux.Segment, at position: Int) async throws -> HLSRemux.Output {
        let gated = live
        if gated { await gate.enter(position) }
        defer { if gated { gate.leave() } }
        try Task.checkCancellation()
        let began = Date()
        var data = try await fetch(segment.url, range: segment.range)
        Diagnostics.shared.record(.debug, "remux", "hls fetched sequence=\(segment.sequence) bytes=\(data.count) seconds=\(String(format: "%.1f", segment.duration)) ms=\(Int(Date().timeIntervalSince(began) * 1000))")
        if let key = segment.key {
            data = try HLSRemux.decrypt(data, key: try await cached(key.url), iv: key.iv ?? HLSRemux.iv(segment.sequence))
        }
        if let initialization = segment.initialization { data = try await cached(initialization) + data }
        try Task.checkCancellation()
        guard let converted else { return try HLSRemux.repackage(MediaPayload.transportStream(data), device: device) }
        await conversions.enter(position)
        defer { conversions.leave() }
        try Task.checkCancellation()
        let converting = Date()
        let output = try await Self.convert(data, device: device, bitRate: converted.bandwidth)
        Diagnostics.shared.record(.debug, "remux", "hls converted sequence=\(segment.sequence) \(output.video)>\(output.picture) bytes=\(output.media[0]?.count ?? 0) ms=\(Int(Date().timeIntervalSince(converting) * 1000))")
        return output
    }

    /// Converts a segment's picture away from the cooperative threads it would hold for seconds. Its times stay the
    /// source's own, with no offset: the sound renditions play from the source on the same clock. The encoder makes no
    /// B-frames and VP9 reorders none, so no picture starts before zero.
    private static func convert(_ data: Data, device: RemuxPlan.Device, bitRate: Int) async throws -> HLSRemux.Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try HLSRemux.repackage(data, device: device, offset: 0, vp9BitRate: bitRate) })
            }
        }
    }

    /// A key or initialization section, fetched once.
    private func cached(_ url: URL) async throws -> Data {
        let task: Task<Data, Error> = lock.withLock {
            if let task = keys[url] { return task }
            let task = Task { [self] in try await fetch(url) }
            keys[url] = task
            return task
        }
        do { return try await task.value }
        catch {
            lock.withLock { _ = keys.removeValue(forKey: url) }
            throw error
        }
    }

    private func fetch(_ url: URL, range: HLSRemux.Segment.ByteRange? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let range { request.setValue("bytes=\(range.offset)-\(range.end - 1)", forHTTPHeaderField: "Range") }
        let (data, response) = try await network.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw TVError.http(status) }
        guard let range else { return data }
        if status == 206 {
            guard let http = response as? HTTPURLResponse,
                  let match = http.value(forHTTPHeaderField: "Content-Range")?.firstMatch(of: /^bytes (\d+)-(\d+)\/(?:\d+|\*)$/),
                  Int(match.1) == range.offset, Int(match.2) == range.end - 1,
                  data.count == range.length else { throw TVError.unsupported("HLS byte range response") }
            return data
        }
        guard data.count >= range.end else { throw TVError.unsupported("HLS byte range") }
        return data[range.offset..<range.end]
    }
}

/// A segment's bytes in memory for FFmpeg, and what it writes for each track.
private final class MemoryMedia {
    let data: Data
    var written: [Int: Data] = [:]
    init(_ data: Data) { self.data = data }
    func take(_ track: Int) -> Data {
        defer { written[track] = nil }
        return written[track] ?? Data()
    }
}

private func memory(_ context: UnsafeMutableRawPointer?) -> MemoryMedia {
    Unmanaged<MemoryMedia>.fromOpaque(context!).takeUnretainedValue()
}

private let memoryRead: TVMReadFunction = { context, offset, buffer, size in
    let media = memory(context)
    guard let buffer, offset >= 0, offset < Int64(media.data.count), size > 0 else { return 0 }
    let count = min(Int(size), media.data.count - Int(offset))
    media.data.withUnsafeBytes { bytes in
        buffer.update(from: bytes.baseAddress!.advanced(by: Int(offset)).assumingMemoryBound(to: UInt8.self), count: count)
    }
    return Int32(count)
}
private let memoryInterrupted: TVMInterruptFunction = { _ in 0 }
private let memoryWrite: TVMWriteFunction = { context, track, bytes, size in
    guard let bytes, size > 0 else { return }
    memory(context).written[Int(track), default: Data()].append(bytes, count: Int(size))
}

/// Lets a few of a live stream's segments download at once, the earliest first: the one AVPlayer needs next doesn't
/// share a slow server with every newer one.
final class FetchGate: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var running = 0
    private var drained = false
    private var waiting: [(position: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(limit: Int) { self.limit = limit }

    func enter(_ position: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if drained || running < limit { running += 1; return true }
                waiting.append((position, continuation))
                waiting.sort { $0.position < $1.position }
                return false
            }
            if now { continuation.resume() }
        }
    }

    /// A download finished: its place goes to the earliest waiting.
    func leave() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !waiting.isEmpty else { running = max(0, running - 1); return nil }
            return waiting.removeFirst().continuation
        }
        next?.resume()
    }

    /// The stream closed: every waiting one goes on (and stops, cancelled).
    func drain() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            drained = true
            running += waiting.count
            defer { waiting = [] }
            return waiting.map(\.continuation)
        }
        all.forEach { $0.resume() }
    }
}
