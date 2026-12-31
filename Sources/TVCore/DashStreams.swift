import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

/// Sources can answer a play request with DASH: separate video and audio files (fragmented MP4) per
/// quality, which AVPlayer cannot open (`dash` in the play result; Yingxia's Bilibili source does this).
/// Every file starts with a `sidx` index of its fragments, so the same files can be described as HLS
/// byte ranges instead: a media playlist per file and a master playlist that pairs each video quality
/// with the audio. AVPlayer reads the playlists through a resource loader, fetches the fragments
/// straight from the CDN with the source's headers, and picks the quality by bandwidth.
///
/// `dash` is `{"video": [Representation], "audio": [Representation], "duration": seconds}`, each
/// representation `{id, label, codecs, width, height, bandwidth, frameRate, range, urls, initialization,
/// indexRange}` (byte ranges as "start-end"; `range` "PQ" for HDR10).
///
/// Dolby pictures and sound come beside them, as `dolbyVision` and `dolbyAudio` (#4011): a version that can't describe
/// them to AVPlayer reads `video` and `audio` alone. A sound's `channels` is HLS's ("6", "16/JOC" for Atmos).
public enum DashStreams {
    public static let scheme = "tvbox-dash"

    /// The qualities a stream from `stream` can be switched to, best first; empty for any other address.
    public static func qualities(for url: URL) -> [StreamQuality] { url.scheme == scheme ? PlaylistStore.shared.qualities(url) : [] }

    /// The DASH files behind an address from `stream`: the quality its playlist names (a single-quality
    /// master), else `quality`, else the best. Nil for any other address.
    public static func files(for url: URL, quality: Int? = nil) -> DashFiles? {
        guard url.scheme == scheme else { return nil }
        let sources = PlaylistStore.shared.sources(url)
        let named = url.lastPathComponent.firstMatch(of: /^master-(\d+)\.m3u8$/).flatMap { Int($0.1) }
        if let wanted = named ?? quality, let match = sources.first(where: { $0.quality == wanted }) { return match }
        return named == nil ? sources.first : nil
    }

    /// An asset for an address from `stream`, or nil for any other address.
    public static func asset(for url: URL) -> AVURLAsset? {
        guard url.scheme == scheme else { return nil }
        let headers = PlaylistStore.shared.headers(url)
        var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        if let agent = headers.first(where: { $0.key.lowercased() == "user-agent" })?.value { options[AVURLAssetHTTPUserAgentKey] = agent }
        let asset = AVURLAsset(url: url, options: options)
        asset.resourceLoader.setDelegate(PlaylistLoader.shared, queue: PlaylistLoader.shared.queue)
        // AVPlayer may read the playlists again at any point of the playback (another quality, after a stall), so
        // what it plays must outlive the next episode's resolutions (#4802).
        PlaylistStore.shared.keep(url)
        return asset
    }

    /// The master playlist address for a play result's `dash`, or nil when it has no usable video.
    /// `danmaku` is the result's comment feed, which the files keep for downloads.
    static func stream(_ dash: [String: JSONValue], headers: [String: String], danmaku: String?, session: URLSession = .shared,
                       showsDolbyVision: Bool = Self.showsDolbyVision) async throws -> URL? {
        func representations(_ key: String) -> [Representation] { (dash[key]?.array ?? []).compactMap { $0.object.flatMap(Representation.init) } }
        let dolby = representations("dolbyVision").map { item in var item = item; item.isDolbyVision = true; return item }
        // A Dolby Vision picture only where the screen shows it: elsewhere the best of the others plays, as before.
        let videos = choose((representations("video") + dolby).filter { showsDolbyVision || !$0.isDolbyVision })
        guard !videos.isEmpty else { return nil }
        // Best first. Only the best is indexed with the videos; the rest are fallbacks (below), so
        // a healthy stream costs no extra requests.
        let audios = representations("dolbyAudio") + representations("audio")
            .enumerated().sorted { ($0.element.bandwidth, -$0.offset) > ($1.element.bandwidth, -$1.offset) }.map(\.element)
        let audio = audios.first

        // Each index is a small range request; a quality whose files are unreachable is left out.
        let indexed = await withTaskGroup(of: (Int, SegmentIndex?).self) { group in
            for (position, item) in (videos + [audio].compactMap { $0 }).enumerated() {
                // A picture the result doesn't name a range for is read from its file (#7092), and a Dolby Vision one always.
                let readsTransfer = position < videos.count && (item.range == "SDR" || item.isDolbyVision)
                group.addTask { (position, try? await index(item, headers: headers, session: session, readsTransfer: readsTransfer)) }
            }
            var found: [Int: SegmentIndex] = [:]
            for await (position, index) in group { found[position] = index }
            return found
        }
        let video = videos.indices.compactMap { position in indexed[position].map { (videos[position], $0) } }.filter { item, index in
            guard item.isDolbyVision, index.dolbyVision == nil else { return true }
            Diagnostics.shared.record(.warning, "dash", "no Dolby Vision configuration in the file quality=\(item.quality) codec=\(item.codecs)")
            return false
        }
        guard !video.isEmpty else { throw TVError.unsupported(L10n.text("The video servers could not be reached. Try again later.")) }
        var sound = audio.flatMap { audio in indexed[videos.count].map { (audio, $0) } }
        // The best audio's index failing used to leave the whole stream silent, however many lower
        // renditions the result named. Try them in descending order; the first that answers is used.
        if sound == nil {
            for candidate in audios.dropFirst() {
                if let index = try? await index(candidate, headers: headers, session: session) {
                    Diagnostics.shared.record(.info, "dash", "audio fallback codecs=\(candidate.codecs) bandwidth=\(candidate.bandwidth)")
                    sound = (candidate, index)
                    break
                }
            }
        }

        // Absolute addresses: AVFoundation resolves nothing relative to a custom scheme.
        let token = PlaylistStore.token()
        func address(_ name: String) -> String { "\(scheme)://\(token)/\(name)" }
        var files: [String: String] = [:]
        var master = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        if let sound {
            files["audio.m3u8"] = media(sound.1)
            master.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,\(sound.0.channels.map { "CHANNELS=\"\($0)\"," } ?? "")URI=\"\(address("audio.m3u8"))\"")
        }
        // Each quality also gets a master of its own, which the player switches to when it is chosen.
        let header = master
        var qualities: [StreamQuality] = []
        var streamInfo: [Int: String] = [:]
        for (position, (item, index)) in video.enumerated() {
            let name = "video-\(position).m3u8"
            files[name] = media(index)
            // An HDR10 (PQ) picture declared SDR is refused outright: AVPlayer fails with -12927 before it plays
            // (#7092; HDR-only episodes whose result or manifest names no range). HLG declared SDR plays, and
            // stays SDR: an HLG label is what some devices refuse (the remuxers' `masterWithoutHLG`).
            let vision = item.isDolbyVision ? index.dolbyVision : nil
            let range = vision?.range ?? (item.range == "SDR" && index.transfer == 16 ? "PQ" : item.range)
            if range != item.range { Diagnostics.shared.record(.info, "dash", "range PQ from the file quality=\(item.quality) codec=\(item.codecs)") }
            let rates = [index.bitRates, sound?.1.bitRates].compactMap { $0 }
            var attributes = ["BANDWIDTH=\(rates.reduce(0) { $0 + $1.peak })", "AVERAGE-BANDWIDTH=\(rates.reduce(0) { $0 + $1.average })",
                              "CODECS=\"\([vision?.codecs ?? item.codecs, sound?.0.codecs].compactMap { $0 }.joined(separator: ","))\"",
                              "RESOLUTION=\(item.width)x\(item.height)", "VIDEO-RANGE=\(range)"]
            if let supplemental = vision?.supplemental { attributes.append("SUPPLEMENTAL-CODECS=\"\(supplemental)\"") }
            // AVPlayer drops an HDR quality without a FRAME-RATE (-12642), and with it the only one there is: 30 stands in.
            if let rate = item.frameRate ?? (range == "SDR" ? nil : 30) { attributes.append(String(format: "FRAME-RATE=%.3f", rate)) }
            if sound != nil { attributes.append("AUDIO=\"audio\"") }
            streamInfo[item.quality] = attributes.joined(separator: ",")
            let variant = ["#EXT-X-STREAM-INF:" + attributes.joined(separator: ","), address(name)]
            master += variant
            let single = "master-\(item.quality).m3u8"
            files[single] = (header + variant).joined(separator: "\n") + "\n"
            if let url = URL(string: address(single)) { qualities.append(StreamQuality(id: item.quality, label: item.label, url: url)) }
        }
        files["master.m3u8"] = master.joined(separator: "\n") + "\n"
        let duration = (dash["duration"]).flatMap { $0.string.flatMap(Double.init) }.flatMap { $0 > 0 ? $0 : nil }
        let cid = danmaku.flatMap(DanmakuSource.bilibiliCID)
        // The files themselves, for downloads: the address whose index answered first.
        let sources = video.map { item, index in
            DashFiles(quality: item.quality, label: item.label,
                      video: [index.url] + item.urls.filter { $0 != index.url },
                      audio: sound.map { audio, index in [index.url] + audio.urls.filter { $0 != index.url } } ?? [],
                      videoInitialization: item.initialization, videoIndex: item.index,
                      audioInitialization: sound?.0.initialization, audioIndex: sound?.0.index,
                      streamInfo: streamInfo[item.quality] ?? "", headers: headers, cid: cid, duration: duration)
        }
        PlaylistStore.shared.add(files, token: token, headers: headers, qualities: qualities, sources: sources)
        Diagnostics.shared.record(.info, "dash", "qualities=\(video.map { "\($0.0.quality)/\($0.0.codecs)" }.joined(separator: ",")) audio=\(sound?.0.codecs ?? "-") dolbyVision=\(dolby.count)\(showsDolbyVision ? "" : " (not this screen)") dolbyAudio=\(representations("dolbyAudio").count) host=\(video[0].1.url.host() ?? "-")")
        guard let master = URL(string: address("master.m3u8")) else { return nil }
        if let cid { DanmakuSource.register(master, bilibiliCID: cid, duration: duration) }
        return master
    }

    /// One stream per quality, in the codec this device decodes best: HEVC where it is hardware
    /// decoded, else AVC, else AV1 where that is. Highest quality first, which AVPlayer starts with.
    /// HDR (PQ) needs HEVC or AV1: AVC files labelled PQ are left out.
    static func choose(_ streams: [Representation]) -> [Representation] {
        let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let av1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        func rank(_ item: Representation) -> Int? {
            let codec = item.codecs.lowercased()
            if ["hvc1", "hev1", "dvh1", "dvhe"].contains(where: codec.hasPrefix) { return hevc ? 0 : nil }
            if codec.hasPrefix("avc1") || codec.hasPrefix("avc3") { return item.range == "PQ" ? nil : 1 }
            if codec.hasPrefix("av01") { return av1 ? 2 : nil }
            return nil
        }
        let usable = streams.filter { rank($0) != nil }
        return Dictionary(grouping: usable, by: \.quality).values
            .compactMap { $0.min { rank($0)! < rank($1)! } }
            .sorted { ($0.quality, $0.bandwidth) > ($1.quality, $1.bandwidth) }
    }

    /// Whether this screen shows Dolby Vision: the TV's own on Apple TV. The Mac only says HDR, and tone maps the rest.
    public static var showsDolbyVision: Bool {
        #if os(macOS)
        AVPlayer.eligibleForHDRPlayback
        #else
        AVPlayer.availableHDRModes.contains(.dolbyVision)
        #endif
    }

    static func media(_ index: SegmentIndex) -> String {
        let address = index.url.absoluteString
        let longest = index.references.map { Double($0.duration) / Double(index.timescale) }.max() ?? 1
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(max(1, Int(longest.rounded(.up))))", "#EXT-X-MEDIA-SEQUENCE:0",
                     "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS",
                     "#EXT-X-MAP:URI=\"\(address)\",BYTERANGE=\"\(index.initialization.count)@\(index.initialization.lowerBound)\""]
        for reference in index.references {
            lines.append(String(format: "#EXTINF:%.5f,", Double(reference.duration) / Double(index.timescale)))
            lines.append("#EXT-X-BYTERANGE:\(reference.size)@\(reference.offset)")
            lines.append(address)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Reads a stream's fragment index, trying its addresses in order. `readsTransfer`: also the transfer function
    /// its initialization section names, in the same request where the index follows it (as in Bilibili's files).
    private static func index(_ item: Representation, headers: [String: String], session: URLSession, readsTransfer: Bool = false) async throws -> SegmentIndex {
        var failure: Error = TVError.invalidURL
        func read(_ bytes: ClosedRange<Int>, from url: URL) async throws -> Data {
            var request = URLRequest(url: url, timeoutInterval: 8)
            headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            request.setValue("bytes=\(bytes.lowerBound)-\(bytes.upperBound)", forHTTPHeaderField: "Range")
            let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: bytes.count)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 206, data.count == bytes.count else { throw TVError.http(status) }
            return data
        }
        let joined = readsTransfer && item.initialization.upperBound + 1 == item.index.lowerBound
        for url in item.urls {
            do {
                let data = try await read(joined ? item.initialization.lowerBound...item.index.upperBound : item.index, from: url)
                var index = try SegmentIndex(sidx: Data(data.suffix(item.index.count)), at: item.index.lowerBound, initialization: item.initialization, url: url)
                if readsTransfer {
                    let head: Data?
                    if joined { head = data.prefix(item.initialization.count) } else { head = try? await read(item.initialization, from: url) }
                    index.transfer = head.flatMap { transfer(initialization: Data($0)) }
                    if item.isDolbyVision { index.dolbyVision = head.flatMap { DashDolbyVision(initialization: Data($0)) } }
                }
                return index
            } catch { failure = error }
        }
        Diagnostics.shared.record(.warning, "dash", "index failed quality=\(item.quality) codec=\(item.codecs): \(failure.localizedDescription)")
        throw failure
    }
}

extension DashStreams {
    /// The transfer characteristics (ISO/IEC 23091-2: 1 BT.709, 16 PQ, 18 HLG) a fragmented MP4's initialization
    /// section names for its picture: the sample entry's `colr` box, else what the HEVC parameter sets say.
    /// Nil when it names none.
    static func transfer(initialization data: Data) -> Int? {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ count: Int) -> Int { (at..<at + count).reduce(0) { $0 << 8 | Int(bytes[$1]) } }
        var named: Int?
        var parameterSets: [[UInt8]] = []
        func walk(_ start: Int, _ end: Int) {
            var cursor = start
            while cursor + 8 <= end {
                var size = number(cursor, 4), header = 8
                if size == 1, cursor + 16 <= end { size = number(cursor + 8, 8); header = 16 } else if size == 0 { size = end - cursor }
                guard size >= header, size <= end - cursor else { return }
                let body = cursor + header, next = cursor + size
                switch String(decoding: bytes[cursor + 4..<cursor + 8], as: UTF8.self) {
                case "moov", "trak", "mdia", "minf", "stbl": walk(body, next)
                case "stsd": walk(body + 8, next)  // version/flags, entry count
                case "hvc1", "hev1", "dvh1", "dvhe", "av01", "avc1", "avc3": walk(body + 78, next)  // the visual sample entry's fields
                case "colr" where next - body >= 10 && String(decoding: bytes[body..<body + 4], as: UTF8.self) == "nclx":
                    named = named ?? number(body + 6, 2)  // colour type, primaries, transfer, matrix
                case "hvcC" where next - body >= 23:
                    var at = body + 23  // the fixed fields, then the arrays of parameter sets
                    for _ in 0..<Int(bytes[body + 22]) {
                        guard at + 3 <= next else { break }
                        let count = number(at + 1, 2); at += 3
                        for _ in 0..<count {
                            guard at + 2 <= next else { break }
                            let length = number(at, 2); at += 2
                            guard length > 0, at + length <= next else { break }
                            parameterSets.append(Array(bytes[at..<at + length])); at += length
                        }
                    }
                default: break
                }
                cursor = next
            }
        }
        walk(0, bytes.count)
        if let named, named != 2 { return named }  // 2: unspecified
        guard !parameterSets.isEmpty else { return nil }
        var description: CMFormatDescription?
        let joined = parameterSets.flatMap { $0 }
        let status = joined.withUnsafeBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            var offset = 0
            let pointers = parameterSets.map { set -> UnsafePointer<UInt8> in defer { offset += set.count }; return base + offset }
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: parameterSets.count, parameterSetPointers: pointers,
                                                                      parameterSetSizes: parameterSets.map(\.count), nalUnitHeaderLength: 4,
                                                                      extensions: nil, formatDescriptionOut: &description)
        }
        guard status == noErr, let description,
              let function = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String else { return nil }
        let functions = [(kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ, 16), (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG, 18),
                         (kCMFormatDescriptionTransferFunction_ITU_R_709_2, 1)]
        return functions.first { $0.0 as String == function }?.1
    }
}

/// One quality of a stream, by the source's quality number.
public struct StreamQuality: Sendable, Hashable, Identifiable {
    public let id: Int
    public let label: String
    public let url: URL
    public init(id: Int, label: String, url: URL) { self.id = id; self.label = label; self.url = url }

    static func label(_ quality: Int, height: Int) -> String {
        switch quality {
        case 127: "8K"
        case 126: "Dolby Vision"
        case 125: "HDR"
        case 120: "4K"
        case 116: "1080P60"
        case 112: "1080P+"
        case 80: "1080P"
        case 74: "720P60"
        case 64: "720P"
        case 32: "480P"
        case 16: "360P"
        default: height > 0 ? "\(height)P" : "\(quality)"
        }
    }
}

/// One quality's DASH files: video and audio, each with its mirror addresses in the order to try them.
public struct DashFiles: Sendable, Hashable {
    public let quality: Int
    public let label: String
    public let video: [URL]
    /// Empty when the stream has no separate audio.
    public let audio: [URL]
    /// Where each file's initialization section and `sidx` index lie, to describe the files as HLS again.
    let videoInitialization: ClosedRange<Int>
    let videoIndex: ClosedRange<Int>
    let audioInitialization: ClosedRange<Int>?
    let audioIndex: ClosedRange<Int>?
    /// The master playlist's EXT-X-STREAM-INF attributes for this quality.
    let streamInfo: String
    /// The headers the CDN wants.
    public let headers: [String: String]
    /// The Bilibili comment track, when the source named one.
    public let cid: String?
    public let duration: Double?
}

/// A DASH representation from a play result's `dash` (`video[]` / `audio[]`).
struct Representation: Sendable {
    let quality: Int
    let label: String
    let codecs: String
    let width: Int
    let height: Int
    let bandwidth: Int
    let frameRate: Double?
    /// "SDR", "PQ" or "HLG", as HLS names video ranges.
    let range: String
    /// The addresses in the order to try them.
    let urls: [URL]
    let initialization: ClosedRange<Int>
    let index: ClosedRange<Int>
    /// A sound's HLS CHANNELS: "6", or "16/JOC" for Dolby Atmos. Nil when the result doesn't say.
    let channels: String?
    /// A Dolby Vision picture, described by its file's own configuration (`DashDolbyVision`).
    var isDolbyVision: Bool

    init?(_ json: [String: JSONValue]) {
        func range(_ text: String?) -> ClosedRange<Int>? {
            let parts = (text ?? "").split(separator: "-").compactMap { Int($0) }
            return parts.count == 2 && parts[0] <= parts[1] ? parts[0]...parts[1] : nil
        }
        func number(_ value: JSONValue?) -> Double? { value?.double ?? value?.string.flatMap(Double.init) }
        guard let quality = number(json["id"]).map(Int.init), let codecs = json["codecs"]?.string, !codecs.isEmpty, !codecs.contains("\""),
              let initialization = range(json["initialization"]?.string), let index = range(json["indexRange"]?.string) else { return nil }
        let urls = (json["urls"]?.array ?? []).compactMap { $0.string.flatMap(URL.init(string:)) }.filter { $0.scheme == "https" || $0.scheme == "http" }
        guard !urls.isEmpty else { return nil }
        self.urls = urls
        self.quality = quality; self.codecs = codecs; self.initialization = initialization; self.index = index
        width = number(json["width"]).map(Int.init) ?? 0
        height = number(json["height"]).map(Int.init) ?? 0
        bandwidth = number(json["bandwidth"]).map(Int.init) ?? 0
        let given = json["label"]?.string ?? ""
        label = given.isEmpty ? StreamQuality.label(quality, height: height) : given
        let videoRange = (json["range"]?.string ?? "SDR").uppercased()
        channels = json["channels"]?.string.flatMap { $0.wholeMatch(of: /\d+(\/JOC)?/) == nil ? nil : $0 }
        isDolbyVision = ["dvh1", "dvhe"].contains(where: codecs.lowercased().hasPrefix)
        self.range = ["PQ", "HLG"].contains(videoRange) ? videoRange : "SDR"
        if let rate = json["frameRate"]?.double { frameRate = rate > 0 ? rate : nil } else {
            let rate = json["frameRate"]?.string ?? ""
            let fraction = rate.split(separator: "/").compactMap { Double($0) }
            frameRate = fraction.count == 2 && fraction[1] > 0 ? fraction[0] / fraction[1] : Double(rate).flatMap { $0 > 0 ? $0 : nil }
        }
    }
}

/// How a master playlist describes a Dolby Vision picture, from the configuration (`dvcC`, `dvvC`) in its file's
/// initialization section. Bilibili's are profile 5 (`dvh1`, Dolby Vision alone) and profile 8 (`hvc1`, an HDR10, SDR
/// or HLG picture that Dolby Vision is added to, which HLS names in SUPPLEMENTAL-CODECS).
struct DashDolbyVision: Sendable, Equatable {
    let codecs: String
    let supplemental: String?
    let range: String

    init?(initialization data: Data) {
        guard let record = RemuxPlan.box("dvcC", in: data) ?? RemuxPlan.box("dvvC", in: data), let vision = RemuxPlan.doviCodec(record) else { return nil }
        if vision.codec.hasPrefix("dvh1.05.") {
            codecs = vision.codec; supplemental = nil; range = "PQ"
            return
        }
        guard vision.codec.hasPrefix("dvh1.08."), let base = [1: ("db1p", "PQ"), 2: ("db2g", "SDR"), 4: ("db4h", "HLG")][vision.compatibility],
              let hevc = RemuxPlan.box("hvcC", in: data).flatMap({ RemuxPlan.hevcCodec($0) }) else { return nil }
        codecs = hevc; supplemental = "\(vision.codec)/\(base.0)"; range = base.1
    }
}

/// A fragmented MP4's `sidx` box: where each fragment is and how long it plays.
struct SegmentIndex: Sendable {
    struct Reference: Sendable { let offset: Int; let size: Int; let duration: Int }
    let timescale: Int
    let references: [Reference]
    let initialization: ClosedRange<Int>
    let url: URL
    /// The transfer characteristics the file's initialization section names (`DashStreams.transfer`), when read.
    var transfer: Int?
    /// What its Dolby Vision configuration says, for a Dolby Vision picture.
    var dolbyVision: DashDolbyVision?

    /// `data` is the box itself, read from byte `start` of the file.
    init(sidx data: Data, at start: Int, initialization: ClosedRange<Int>, url: URL) throws {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ count: Int) -> Int { (at..<at + count).reduce(0) { $0 << 8 | Int(bytes[$1]) } }
        guard bytes.count >= 32, String(decoding: bytes[4..<8], as: UTF8.self) == "sidx" else { throw TVError.unsupported("no sidx box") }
        let size = number(0, 4)
        let version = bytes[8]
        var cursor = 16  // size, type, version/flags, reference_ID
        let timescale = number(cursor, 4); cursor += 4
        let wide = version == 0 ? 4 : 8
        guard bytes.count >= cursor + 2 * wide + 4 else { throw TVError.unsupported("short sidx box") }
        cursor += wide  // earliest_presentation_time
        let firstOffset = number(cursor, wide); cursor += wide
        cursor += 2
        let count = number(cursor, 2); cursor += 2
        guard timescale > 0, count > 0, bytes.count >= cursor + count * 12 else { throw TVError.unsupported("short sidx box") }
        var offset = start + size + firstOffset
        var references: [Reference] = []
        for _ in 0..<count {
            let word = number(cursor, 4)
            // A reference to another sidx (hierarchical index) is not a media fragment.
            guard word >> 31 == 0 else { throw TVError.unsupported("hierarchical sidx") }
            let length = word & 0x7fff_ffff
            references.append(Reference(offset: offset, size: length, duration: number(cursor + 4, 4)))
            offset += length; cursor += 12
        }
        self.timescale = timescale; self.references = references; self.initialization = initialization; self.url = url
    }

    /// Peak and average bits per second over the fragments, for the master playlist.
    var bitRates: (peak: Int, average: Int) {
        let seconds = references.reduce(0.0) { $0 + Double($1.duration) } / Double(timescale)
        let bytes = references.reduce(0) { $0 + $1.size }
        let peak = references.map { Double($0.size * 8) / max(0.001, Double($0.duration) / Double(timescale)) }.max() ?? 0
        return (Int(peak), seconds > 0 ? Int(Double(bytes * 8) / seconds) : Int(peak))
    }
}

/// The generated playlists, kept for the few most recent playbacks.
final class PlaylistStore: @unchecked Sendable {
    static let shared = PlaylistStore()
    private let lock = NSLock()
    private var streams: [String: [String: String]] = [:]
    private var choices: [String: [StreamQuality]] = [:]
    private var files: [String: [DashFiles]] = [:]
    private var requestHeaders: [String: [String: String]] = [:]
    private var order: [String] = []
    /// The playbacks a player was given (`DashStreams.asset`), newest last. Resolving the next episode ahead adds a
    /// playback every few minutes while a long video plays, which pushed the one playing out of `order`; then
    /// AVPlayer's next playlist read failed with "This playback has expired" mid-video (#4802). These stay.
    private var kept: [String] = []
    /// Playbacks kept besides the last four added: the one playing, the next one a gapless queue holds, and one more.
    static let keptCount = 3

    /// A new playback's identity, used as the playlist addresses' host.
    static func token() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
    func add(_ playlists: [String: String], token: String, headers: [String: String] = [:], qualities: [StreamQuality] = [], sources: [DashFiles] = []) {
        lock.withLock {
            streams[token] = playlists; choices[token] = qualities; files[token] = sources; requestHeaders[token] = headers; order.append(token)
            trim()
        }
    }
    /// Keeps the playback behind `url` while players newer than `keptCount` haven't replaced it.
    func keep(_ url: URL) {
        guard let token = url.host() else { return }
        lock.withLock {
            guard streams[token] != nil else { return }
            kept.removeAll { $0 == token }
            kept.append(token)
            if kept.count > Self.keptCount { kept.removeFirst(kept.count - Self.keptCount) }
            trim()
        }
    }
    /// At most four playbacks besides the kept ones; the oldest go first. One no longer kept goes the usual way.
    /// Called with the lock held.
    private func trim() {
        while order.filter({ !kept.contains($0) }).count > 4, let index = order.firstIndex(where: { !kept.contains($0) }) {
            let old = order.remove(at: index)
            streams[old] = nil; choices[old] = nil; files[old] = nil; requestHeaders[old] = nil
        }
    }
    func sources(_ url: URL) -> [DashFiles] {
        guard let token = url.host() else { return [] }
        return lock.withLock { files[token] ?? [] }
    }
    func headers(_ url: URL) -> [String: String] {
        guard let token = url.host() else { return [:] }
        return lock.withLock { requestHeaders[token] ?? [:] }
    }
    func qualities(_ url: URL) -> [StreamQuality] {
        guard let token = url.host() else { return [] }
        return lock.withLock { choices[token] ?? [] }
    }
    func playlist(_ url: URL) -> String? {
        guard let token = url.host() else { return nil }
        return lock.withLock { streams[token]?[url.lastPathComponent] }
    }
}

/// Answers AVPlayer's requests for `tvbox-dash://` playlists; media requests go to the CDN directly.
final class PlaylistLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let shared = PlaylistLoader()
    let queue = DispatchQueue(label: "tvbox.dash.playlists")

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = loadingRequest.request.url, url.scheme == DashStreams.scheme else { return false }
        guard let text = PlaylistStore.shared.playlist(url) else {
            loadingRequest.finishLoading(with: TVError.unsupported(L10n.text("This playback has expired. Open the video again.")))
            return true
        }
        loadingRequest.dataRequest?.respond(with: Data(text.utf8))
        loadingRequest.finishLoading()
        return true
    }
}
