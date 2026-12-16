import AVFoundation
import Foundation

/// Reads what an audio address really serves: the first 256 KiB at most, by Range, parsed for the
/// format, and the platform decoder when the header leaves the codec or duration open. Extensions,
/// Content-Type and provider labels are never evidence; both CDNs sent FLAC as audio/x-ogg or
/// audio/mpeg in testing.
public struct MusicProber: Sendable {
    public typealias Inspector = @Sendable (ResolvedMusicStream) async throws -> MusicProbeResult
    let transport: MusicTransport
    let inspector: Inspector?
    static let byteLimit = 256 * 1024
    /// For the header read and the decoder together.
    static let timeout: TimeInterval = 3

    public init(transport: MusicTransport = URLSessionMusicTransport(), inspector: Inspector? = AVFoundationMusicInspector.inspect) {
        self.transport = transport; self.inspector = inspector
    }

    public func probe(_ stream: ResolvedMusicStream, expected: Double?) async throws -> MusicProbeResult {
        let start = Date()
        var request = MusicHTTP.request(stream.url, timeout: Self.timeout, headers: stream.headers)
        request.setValue("bytes=0-\(Self.byteLimit - 1)", forHTTPHeaderField: "Range")
        let transport = transport, ranged = request
        let response = try await MusicHTTP.withTimeout(Self.timeout) { try await transport.send(ranged, limit: Self.byteLimit) }
        switch response.status {
        case 200, 206: break
        case 403, 404, 410: throw MusicProviderError.noResource
        case 429: throw MusicProviderError.rateLimited(until: response.retryAfter())
        default: throw MusicProviderError.invalidResponse("audio HTTP \(response.status)")
        }
        let total = Self.totalLength(response)
        var result = Self.sniff(response.body, totalLength: total)
        let settled = result.map { $0.format.codec != .unknown && $0.duration != nil } ?? false
        if !settled, let inspector {
            let left = Self.timeout - Date().timeIntervalSince(start)
            if left > 0.3, let deep = try? await MusicHTTP.withTimeout(left, { try await inspector(stream) }) {
                if var header = result {
                    if header.format.codec == .unknown { header.format = deep.format }
                    header.format.sampleRate = header.format.sampleRate ?? deep.format.sampleRate
                    header.format.bitDepth = header.format.bitDepth ?? deep.format.bitDepth
                    header.duration = header.duration ?? deep.duration
                    header.evidence.formUnion(deep.evidence)
                    result = header
                } else {
                    result = deep
                }
            }
        }
        guard var result, result.format.codec != .unknown else {
            throw MusicProviderError.unsupportedFormat("unrecognized audio header")
        }
        result.byteLength = total
        result.completeness = Self.completeness(duration: result.duration, expected: expected)
        return result
    }

    /// Complete when the audio is as long as the recording (within `max(3 s, 2%)`), a preview when
    /// clearly shorter. With either length unknown it stays unknown: a short song is not a preview.
    public static func completeness(duration: Double?, expected: Double?) -> MusicCompleteness {
        guard let duration, duration > 0, let expected, expected > 0 else { return .unknown }
        return duration < expected - MusicMatching.durationTolerance(expected) ? .preview : .complete
    }

    static func totalLength(_ response: MusicHTTPResponse) -> Int? {
        if let range = response.headers["content-range"], let slash = range.lastIndex(of: "/"), let total = Int(range[range.index(after: slash)...]) {
            return total
        }
        return response.status == 200 ? response.headers["content-length"].flatMap { Int($0) } : nil
    }

    // MARK: - Headers

    /// The format, and the duration when the header holds it, from a file's first bytes.
    public static func sniff(_ data: Data, totalLength: Int?) -> MusicProbeResult? {
        let bytes = [UInt8](data)
        var offset = 0
        // ID3v2 tags precede FLAC and MP3 audio: "ID3", version, flags, then a syncsafe size.
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let size = Int(bytes[6] & 0x7F) << 21 | Int(bytes[7] & 0x7F) << 14 | Int(bytes[8] & 0x7F) << 7 | Int(bytes[9] & 0x7F)
            offset = 10 + size + (bytes[5] & 0x10 != 0 ? 10 : 0)
        }
        guard bytes.count >= offset + 4 else { return nil }
        if bytes[offset..<offset + 4] == [0x66, 0x4C, 0x61, 0x43] { return flac(bytes, at: offset + 4) }
        if offset == 0, bytes.count >= 12, bytes[0..<4] == [0x52, 0x49, 0x46, 0x46], bytes[8..<12] == [0x57, 0x41, 0x56, 0x45] { return wav(bytes) }
        if offset == 0, bytes[0..<4] == [0x4F, 0x67, 0x67, 0x53] { return ogg(bytes) }
        if offset == 0, bytes.count >= 8, bytes[4..<8] == [0x66, 0x74, 0x79, 0x70] {
            return mp4(bytes)
        }
        return mpeg(bytes, at: offset, totalLength: totalLength)
    }

    /// A fast-start M4A already holds its audio description and length in the prefix just read. Opening the same
    /// remote asset again to learn them adds a second connection before sound (#7112). Only complete, ordinary
    /// AAC/ALAC audio entries are read here; missing, encrypted or unfamiliar entries keep the decoder fallback.
    static func mp4(_ bytes: [UInt8]) -> MusicProbeResult {
        typealias Box = (name: String, body: Range<Int>)
        func uint(_ at: Int, _ count: Int) -> UInt64 {
            bytes[at..<at + count].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func boxes(in range: Range<Int>) -> [Box] {
            var result: [Box] = [], at = range.lowerBound
            while range.upperBound - at >= 8 {
                let name = String(bytes: bytes[at + 4..<at + 8], encoding: .isoLatin1) ?? ""
                var size = uint(at, 4), header = 8
                if size == 1 {
                    guard range.upperBound - at >= 16 else { break }
                    size = uint(at + 8, 8); header = 16
                } else if size == 0 { size = UInt64(range.upperBound - at) }
                // Compare before converting or adding: malformed 64-bit box sizes must never overflow.
                guard size >= header, size <= UInt64(range.upperBound - at) else { break }
                let end = at + Int(size)
                result.append((name, at + header..<end))
                at = end
            }
            return result
        }
        let unknown = MusicProbeResult(format: MusicAudioFormat(codec: .unknown), duration: nil, evidence: [.header])
        guard let movie = boxes(in: bytes.indices).first(where: { $0.name == "moov" }) else { return unknown }
        for track in boxes(in: movie.body) where track.name == "trak" {
            guard let media = boxes(in: track.body).first(where: { $0.name == "mdia" }) else { continue }
            let children = boxes(in: media.body)
            guard let handler = children.first(where: { $0.name == "hdlr" }), handler.body.count >= 12,
                  bytes[handler.body.lowerBound + 8..<handler.body.lowerBound + 12].elementsEqual("soun".utf8),
                  let info = children.first(where: { $0.name == "minf" }),
                  let table = boxes(in: info.body).first(where: { $0.name == "stbl" }),
                  let descriptions = boxes(in: table.body).first(where: { $0.name == "stsd" }), descriptions.body.count >= 8,
                  uint(descriptions.body.lowerBound + 4, 4) == 1,
                  let entry = boxes(in: descriptions.body.lowerBound + 8..<descriptions.body.upperBound).first,
                  entry.body.count >= 28, uint(entry.body.lowerBound + 8, 2) == 0 else { continue }
            let codec: MusicCodec
            switch entry.name {
            case "mp4a": codec = .aac
            case "alac": codec = .alac
            default: continue
            }
            let rate = Int(uint(entry.body.lowerBound + 24, 4) >> 16)
            var format = MusicAudioFormat(codec: codec, sampleRate: rate > 0 ? rate : nil)
            if codec == .alac,
               let config = boxes(in: entry.body.lowerBound + 28..<entry.body.upperBound).first(where: { $0.name == "alac" }),
               config.body.count >= 28 {
                let depth = Int(bytes[config.body.lowerBound + 9]), rate = Int(uint(config.body.lowerBound + 24, 4))
                if (1...32).contains(depth) { format.bitDepth = depth }
                if rate > 0 { format.sampleRate = rate }
            }
            var duration: Double?
            // Use this audio track's length, never a video's mvhd or another track's mdhd.
            if let header = children.first(where: { $0.name == "mdhd" }), header.body.count >= 20 {
                let at = header.body.lowerBound, version = bytes[at]
                if version == 0 || version == 1 && header.body.count >= 32 {
                    let scale = uint(at + (version == 0 ? 12 : 20), 4)
                    let units = uint(at + (version == 0 ? 16 : 24), version == 0 ? 4 : 8)
                    let unknownLength = version == 0 ? UInt64(UInt32.max) : UInt64.max
                    if scale > 0, units > 0, units != unknownLength { duration = Double(units) / Double(scale) }
                }
            }
            return MusicProbeResult(format: format, duration: duration, evidence: [.header])
        }
        return unknown
    }

    /// FLAC's STREAMINFO block: sample rate (20 bits), channels (3), bits per sample (5), total samples (36).
    static func flac(_ bytes: [UInt8], at start: Int) -> MusicProbeResult? {
        guard bytes.count >= start + 4 + 18, bytes[start] & 0x7F == 0 else { return nil }
        let info = start + 4 + 10
        let rate = Int(bytes[info]) << 12 | Int(bytes[info + 1]) << 4 | Int(bytes[info + 2]) >> 4
        let depth = (Int(bytes[info + 2] & 0x01) << 4 | Int(bytes[info + 3]) >> 4) + 1
        let samples = Int(bytes[info + 3] & 0x0F) << 32 | Int(bytes[info + 4]) << 24 | Int(bytes[info + 5]) << 16 | Int(bytes[info + 6]) << 8 | Int(bytes[info + 7])
        guard rate > 0 else { return nil }
        return MusicProbeResult(format: MusicAudioFormat(codec: .flac, sampleRate: rate, bitDepth: depth),
                                duration: samples > 0 ? Double(samples) / Double(rate) : nil, evidence: [.header])
    }

    static func wav(_ bytes: [UInt8]) -> MusicProbeResult? {
        var index = 12, rate = 0, depth = 0, channels = 0, dataSize: Int?
        while index + 8 <= bytes.count {
            let id = bytes[index..<index + 4], size = le32(bytes, index + 4)
            if id == [0x66, 0x6D, 0x74, 0x20], index + 24 <= bytes.count {
                channels = Int(bytes[index + 10]) | Int(bytes[index + 11]) << 8
                rate = le32(bytes, index + 12)
                depth = index + 24 <= bytes.count ? Int(bytes[index + 22]) | Int(bytes[index + 23]) << 8 : 0
            } else if id == [0x64, 0x61, 0x74, 0x61] {
                dataSize = size; break
            }
            index += 8 + size + (size & 1)
        }
        guard rate > 0 else { return nil }
        let bytesPerSecond = rate * max(channels, 1) * max(depth, 8) / 8
        return MusicProbeResult(format: MusicAudioFormat(codec: .wav, sampleRate: rate, bitDepth: depth > 0 ? depth : nil),
                                duration: dataSize.map { Double($0) / Double(bytesPerSecond) }, evidence: [.header])
    }

    static func ogg(_ bytes: [UInt8]) -> MusicProbeResult? {
        let window = Array(bytes.prefix(256))
        func find(_ marker: [UInt8]) -> Int? {
            guard window.count >= marker.count else { return nil }
            return (0...(window.count - marker.count)).first { window[$0..<$0 + marker.count].elementsEqual(marker) }
        }
        if let at = find(Array("OpusHead".utf8)), at + 16 <= window.count {
            return MusicProbeResult(format: MusicAudioFormat(codec: .opus, sampleRate: le32(window, at + 12)), duration: nil, evidence: [.header])
        }
        if let at = find([0x01] + Array("vorbis".utf8)), at + 16 <= window.count {
            return MusicProbeResult(format: MusicAudioFormat(codec: .vorbis, sampleRate: le32(window, at + 12)), duration: nil, evidence: [.header])
        }
        if let at = find([0x7F] + Array("FLAC".utf8)), let inner = flac(window, at: at + 13) {
            return inner
        }
        return nil
    }

    private static let mp3Rates: [[Int]] = [[11025, 12000, 8000], [], [22050, 24000, 16000], [44100, 48000, 32000]]
    private static let mpeg1Layer3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    private static let mpeg2Layer3 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    private static let aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// MP3 or ADTS AAC frames. MP3 duration comes from a Xing/Info header, or from the file size at a constant bit rate.
    static func mpeg(_ bytes: [UInt8], at offset: Int, totalLength: Int?) -> MusicProbeResult? {
        guard bytes.count >= offset + 4, bytes[offset] == 0xFF, bytes[offset + 1] & 0xE0 == 0xE0 else { return nil }
        let b1 = bytes[offset + 1], b2 = bytes[offset + 2]
        let version = Int(b1 >> 3 & 0x03), layer = Int(b1 >> 1 & 0x03)
        if layer == 0 {
            // ADTS: the layer bits are zero.
            let index = Int(b2 >> 2 & 0x0F)
            return MusicProbeResult(format: MusicAudioFormat(codec: .aac, sampleRate: index < aacRates.count ? aacRates[index] : nil), duration: nil, evidence: [.header])
        }
        guard layer == 1, version != 1 else { return nil }
        let rateIndex = Int(b2 >> 2 & 0x03), bitrateIndex = Int(b2 >> 4)
        guard rateIndex < 3, bitrateIndex > 0, bitrateIndex < 15 else { return nil }
        let sampleRate = mp3Rates[version][rateIndex]
        let bitrate = (version == 3 ? mpeg1Layer3 : mpeg2Layer3)[bitrateIndex]
        var duration: Double?
        let window = Array(bytes[offset..<min(bytes.count, offset + 200)])
        let xing = (0..<max(0, window.count - 12)).first { i in
            window[i..<i + 4].elementsEqual("Xing".utf8) || window[i..<i + 4].elementsEqual("Info".utf8)
        }
        if let xing, be32(window, xing + 4) & 1 != 0 {
            let frames = be32(window, xing + 8)
            duration = Double(frames * (version == 3 ? 1152 : 576)) / Double(sampleRate)
        } else if let totalLength, totalLength > offset {
            duration = Double(totalLength - offset) * 8 / Double(bitrate * 1000)
        }
        return MusicProbeResult(format: MusicAudioFormat(codec: .mp3, sampleRate: sampleRate, bitrate: xing == nil ? bitrate : nil),
                                duration: duration, evidence: [.header])
    }

    private static func le32(_ bytes: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= bytes.count else { return 0 }
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }
    private static func be32(_ bytes: [UInt8], _ at: Int) -> Int {
        guard at + 4 <= bytes.count else { return 0 }
        return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    }
}

/// The platform decoder's view of a stream: whether it can play it, its codec, sample rate, bit
/// depth (for FLAC and ALAC, from the format flags) and duration.
public enum AVFoundationMusicInspector {
    @Sendable public static func inspect(_ stream: ResolvedMusicStream) async throws -> MusicProbeResult {
        let asset = AVURLAsset(url: stream.url, options: stream.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        guard try await asset.load(.isPlayable) else { throw MusicProviderError.unsupportedFormat("not playable here") }
        let duration = try await asset.load(.duration)
        let seconds = duration.seconds.isFinite && duration.seconds > 0 ? duration.seconds : nil
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first else {
            // HLS lists no tracks before it plays; its variants name the audio they carry (#6981: a spider's song as
            // an HLS playlist, which the player plays, was turned away as an unrecognized header).
            if let codec = try? await variantCodec(of: asset) {
                return MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: seconds, evidence: [.decoder])
            }
            throw MusicProviderError.unsupportedFormat("no audio track")
        }
        let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        let codec = Self.codec(CMFormatDescriptionGetMediaSubType(description))
        let depth: Int? = switch codec {
        case .flac, .alac: basic.flatMap { losslessDepth($0.mFormatFlags) }
        case .wav: basic.map { Int($0.mBitsPerChannel) }
        default: nil
        }
        let rate = basic.map { Int($0.mSampleRate) }.flatMap { $0 > 0 ? $0 : nil }
        return MusicProbeResult(format: MusicAudioFormat(codec: codec, sampleRate: rate, bitDepth: depth), duration: seconds, evidence: [.decoder])
    }

    /// The codec of an audio format ID; `.unknown` for one Music doesn't name.
    static func codec(_ format: AudioFormatID) -> MusicCodec {
        switch format {
        case kAudioFormatFLAC: .flac
        case kAudioFormatAppleLossless: .alac
        case kAudioFormatLinearPCM: .wav
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: .aac
        case kAudioFormatMPEGLayer3: .mp3
        case kAudioFormatOpus: .opus
        default: .unknown
        }
    }

    /// The codec an HLS multivariant playlist's variants say their audio is in (`CODECS`), the first one known; nil for
    /// anything else (a media playlist has no variants).
    static func variantCodec(of asset: AVURLAsset) async throws -> MusicCodec? {
        try await asset.load(.variants).lazy.compactMap { $0.audioAttributes?.formatIDs }.joined()
            .map(codec).first { $0 != .unknown }
    }

    /// `kAppleLosslessFormatFlag_16BitSourceData` and its siblings, which FLAC descriptions share.
    static func losslessDepth(_ flags: AudioFormatFlags) -> Int? {
        switch flags {
        case 1: 16
        case 2: 20
        case 3: 24
        case 4: 32
        default: nil
        }
    }
}

/// Addresses resolved during one playback, so switching channels or recovering reuses them. A new
/// song starts a new cache: an address whose lifetime is unknown is resolved again next time.
public actor MusicStreamCache {
    struct Entry: Sendable { var stream: ResolvedMusicStream; var probe: MusicProbeResult }
    private var entries: [String: Entry] = [:]
    public init() {}
    func get(_ id: String, now: Date = Date()) -> Entry? {
        guard let entry = entries[id] else { return nil }
        // Known lifetimes end 30 seconds early, so playback doesn't start on a dying address.
        if let expires = entry.stream.expiresAt, expires.timeIntervalSince(now) < 30 { entries[id] = nil; return nil }
        return entry
    }
    func put(_ id: String, _ entry: Entry) { entries[id] = entry }
    public func invalidate(_ id: String) { entries[id] = nil }
}

/// The next song's channel, found while the current song plays, so the next one starts as this one
/// ends rather than after the channels are searched again (#834). Used only for a short while: addresses expire.
public struct MusicPreparedSelection: Sendable {
    /// The queue's track it was found for; the selection's own track can be a wider match of it.
    public let trackID: String
    public let selection: MusicPlaybackSelection
    /// The addresses found, which recovering and switching channels reuse.
    public let cache: MusicStreamCache
    public let preparedAt: Date
    /// How long a found channel is used without asking again, as when playback was paused near the end.
    public static let lifetime: TimeInterval = 15 * 60

    public init(trackID: String, selection: MusicPlaybackSelection, cache: MusicStreamCache, preparedAt: Date = Date()) {
        self.trackID = trackID; self.selection = selection; self.cache = cache; self.preparedAt = preparedAt
    }

    /// Let sound start before spending requests on one successor. Preparing early also helps manual Next and tracks
    /// with no known duration; waiting until the last 25 seconds missed both (#7112).
    public static func isDue(position: Double, duration: Double?) -> Bool {
        guard position.isFinite, position >= 3 else { return false }
        return duration.map { $0.isFinite && position < $0 } ?? true
    }

    /// Whether it may play `trackID` now: the same song, found recently, and its address not about to expire.
    public func usable(for trackID: String, now: Date = Date()) -> Bool {
        guard trackID == self.trackID, now.timeIntervalSince(preparedAt) < Self.lifetime else { return false }
        if let expires = selection.stream.expiresAt, expires.timeIntervalSince(now) < 30 { return false }
        return true
    }
}

/// Picks the channel a track plays from: candidates in order (each catalog's primary provider,
/// then fallbacks), at most two at a time, each resolved and probed. The first complete,
/// playable lossless stream wins at once; otherwise, when the budget or the candidates run out,
/// the best found by completeness, losslessness and format, or a clear failure.
public struct MusicResolver: Sendable {
    let providers: [MusicProviderID: any MusicStreamProvider]
    let prober: MusicProber
    let health: MusicHealth
    /// Finds the track in catalogs it was not found in, when every channel it has failed.
    let companions: MusicCompanionFinder?
    /// For one selection, resolution and probing together.
    var budget: TimeInterval = 15
    /// How long the song's own channels have before the other catalogs are searched for it: most answer well within
    /// it, and a search for every song played or prepared is more than the catalogs allow (#2662).
    var lookupDelay: TimeInterval = 2.5
    var parallel = 2
    /// The order to ask in: the subscription's, then the listener's LX Music sources.
    let routes: MusicRoutes
    /// Whether a subscription lists music channels. Without one only LX Music sources are asked, and when they find
    /// nothing the failure says what is missing rather than what the last source did (#979).
    var channelsListed = true
    /// Whether any channel (a listed one, an LX Music source or a music extension) can be asked at all.
    public var hasChannels: Bool { !providers.isEmpty }
    /// Channels that only play the songs they list themselves (a source marked music, switched off in the play order).
    var ownSongsOnly: Set<MusicProviderID> = []

    /// A channel the listener added besides LX Music: a `yingxiaMusic` channel, a music extension or a marked spider.
    /// LX alone is deliberately not one — with only LX the miss says a channel is missing (#979). Used so an enabled
    /// extension or spider (#6643) no longer makes a failure claim that no subscription lists music channels.
    static func listsChannels(besidesLX channels: [any MusicStreamProvider]) -> Bool {
        channels.contains { !$0.id.isLX }
    }

    public init(routes: MusicRoutes = .current, providers: [any MusicStreamProvider], prober: MusicProber = MusicProber(), health: MusicHealth = .shared,
                companions: MusicCompanionFinder? = nil, budget: TimeInterval = 15, lookupDelay: TimeInterval = 2.5) {
        self.routes = routes
        self.providers = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.prober = prober; self.health = health; self.companions = companions; self.budget = budget
        self.lookupDelay = lookupDelay
    }

    /// The providers the viewer left on.
    public init(preferences: MusicPreferences, transport: MusicTransport = URLSessionMusicTransport(), health: MusicHealth = .shared) {
        var list: [any MusicStreamProvider] = []
        if preferences.enabled(.extension), let extensions = MusicExtensionProvider() { list.append(extensions) }
        if let listing = CloudMusic.current {
            for channel in listing.channels where preferences.enabled(channel.id) {
                list.append(CloudMusicProvider(channel: channel, api: listing.api, key: preferences.key(channel.id), health: health))
            }
        }
        // Each LX Music source and each source marked music is a channel of its own, in the play order (`MusicSearchOrder`).
        if preferences.enabled(.lx) {
            list += LXSourceLibrary.shared.enabled.compactMap { LXMusicProvider(sources: [$0], id: .lxSource($0.id), health: health) }
        }
        let spiders = preferences.enabled(.spider) ? MusicSpiders.shared.all.compactMap { MusicSpiderProvider(only: $0.id) } : []
        list += spiders
        self.init(providers: list, prober: MusicProber(transport: transport), health: health,
                  companions: MusicCompanionFinder(catalogs: MusicSearchModel.defaultCatalogs(transport: transport, health: health)
                                                   + (spiders.isEmpty ? [] : [MusicSpiderCatalog()])))
        channelsListed = Self.listsChannels(besidesLX: list)
        // A source marked music the listener switched off is no longer asked for other songs; its own still play.
        ownSongsOnly = Set(spiders.map(\.id).filter { !preferences.enabled($0) })
    }

    public func candidates(for track: MusicTrack) -> [MusicCandidate] {
        let listed = routes.order.compactMap { route -> MusicCandidate? in
            let platform = route.platform, provider = route.provider
            guard let songID = track.ids[platform], let resolver = providers[provider], resolver.platforms.contains(platform),
                  resolver.serves(songID, platform: platform),
                  !ownSongsOnly.contains(provider) || track.id == platform.rawValue + ":" + songID else { return nil }
            return MusicCandidate(platform: platform, songID: songID, provider: provider)
        }
        // A music extension's own song plays from what the extension gives; after the other channels when the
        // song was also found in a catalog.
        guard let songID = track.ids[.ext], providers[.extension]?.platforms.contains(.ext) == true else { return listed }
        return listed + [MusicCandidate(platform: .ext, songID: songID, provider: .extension)]
    }

    private struct Found: Sendable {
        var candidate: MusicCandidate
        var stream: ResolvedMusicStream
        var probe: MusicProbeResult
        var order: Int
    }

    private typealias Attempt = (MusicCandidate, Result<(ResolvedMusicStream, MusicProbeResult), MusicProviderError>, Double)
    private typealias CatalogPick = (candidate: MusicCandidate, track: MusicTrack)
    private enum WaveEvent: Sendable {
        case ready(CatalogPick)
        case reply(Attempt, alternateTrack: MusicTrack? = nil)
        case unavailable
    }
    private static let parallelCatalogDelay: Duration = .milliseconds(1_250)

    public func select(_ track: MusicTrack, preference: MusicQualityPreference, excluding: Set<String> = [],
                       cache: MusicStreamCache = MusicStreamCache(), hedgeSlowLX: Bool = false,
                       hedgeSlowCatalogs: Bool = true,
                       onAttempts: (@Sendable ([MusicAttempt]) -> Void)? = nil) async throws -> MusicPlaybackSelection {
        let deadline = Date().addingTimeInterval(budget)
        let quality = preference.requested
        var (queue, cooling) = await pending(for: track, asked: excluding)
        // No channel that is on serves the song's own catalog (they were turned off, or the subscription has none for
        // it): the same recording is looked for in the catalogs whose channels are on before giving up. It used to
        // fail here at once, before the lookup below could run, so a song that played through another catalog's
        // channel stopped playing when the channels that only failed were turned off (#5297).
        var current = track, lookedFirst = false
        if queue.isEmpty, candidates(for: track).isEmpty, let companions, companions.catalogs.contains(where: { catalog in
            track.ids[catalog.platform] == nil && providers.values.contains { $0.platforms.contains(catalog.platform) }
        }) {
            lookedFirst = true
            let timeout = min(6, deadline.timeIntervalSinceNow - 1.5)
            if timeout >= 0.5, let more = await companions.find(track, timeout: timeout), more.ids.count > track.ids.count {
                current = more
                (queue, cooling) = await pending(for: more, asked: excluding)
            }
        }
        guard !queue.isEmpty else {
            if !channelsListed { throw MusicProviderError.noChannels }
            throw providers.isEmpty ? MusicProviderError.authRequired : MusicProviderError.noResource
        }
        var attempts: [MusicAttempt] = [], found: [Found] = [], order = 0
        // A song from an album or a playlist lists one catalog, so only that catalog's channels can play it. The same
        // recording in the other catalogs is looked for alongside them once they have had `lookupDelay` without an
        // answer, or at once when none is left to ask: looked for only after they had all failed, there was no time
        // left when they failed by timing out, and every song of a QQ Music or NetEase album was skipped in turn
        // (#2505). A channel that answers first cancels it before it asks any catalog. Used only when the song's own
        // channels find nothing.
        let looked = MusicLookupGate(), delay = lookupDelay
        let wider: Task<MusicTrack?, Never>? = lookedFirst ? nil : companions.map { finder in
            Task {
                defer { looked.markDone() }
                let due = Date().addingTimeInterval(delay)
                while !looked.isOpen, Date() < due {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
                }
                // Inside the budget, however late it starts (#2531).
                let timeout = min(6, deadline.timeIntervalSinceNow - 1.5)
                guard !Task.isCancelled, timeout >= 0.5 else { return nil }
                return await finder.find(track, timeout: timeout)
            }
        }
        defer { wider?.cancel() }
        var widened = wider == nil, armedParallel = false

        while !queue.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0.5 else { break }
            if !found.isEmpty, let first = queue.first, cooling.contains(first) { break }
            // Each catalog's primary channel runs alongside the other's; a fallback, or a channel
            // cooling down, only runs alone, after what came before it failed.
            let together = queue.prefix(parallel).prefix { routes.isPrimary($0) && !cooling.contains($0) }
            let wave = together.isEmpty ? [queue[0]] : Array(together)
            queue.removeFirst(wave.count)
            let asking = current, first = wave[0]
            let checked = Set(attempts.map(\.candidate.id)).union(excluding).union(wave.map(\.id))
            let lookup = widened ? nil : wider
            let knownAlternate = queue.contains { $0.platform != first.platform && !cooling.contains($0) }
            let mayFindAlternate = lookup != nil && companions?.catalogs.contains { catalog in
                catalog.platform != first.platform && asking.ids[catalog.platform] == nil && providers.values.contains { $0.platforms.contains(catalog.platform) }
            } == true
            // Lossless Only, started by the listener: a channel running alone (a cooling one too) that is slow to
            // answer gets one matched catalog's channel beside it after `parallelCatalogDelay`. Whether that one is
            // asked depends only on its own channel's health.
            let parallelCatalog = hedgeSlowLX && hedgeSlowCatalogs && preference.wantsLossless && parallel > 1 &&
                wave.count == 1 && !armedParallel && (knownAlternate || mayFindAlternate)
            armedParallel = armedParallel || parallelCatalog
            // Give a matching catalog first choice of the second lookup. If the search finds none,
            // the waiting LX channel can use it for another source without a second delay.
            let lxFallback = parallelCatalog && !knownAlternate && first.provider.isLX && preference == .losslessOnly
                ? AsyncStream<Void>.makeStream() : nil
            let winner: (Found, MusicTrack?)? = await withTaskGroup(of: WaveEvent.self) { group in
                for candidate in wave {
                    group.addTask {
                        defer { if parallelCatalog { looked.finishPrimary() } }
                        return .reply(await attempt(candidate, track: asking, quality: quality, timeout: remaining, cache: cache,
                                                    hedgeSlowLX: hedgeSlowLX && wave.count == 1 && !parallelCatalog,
                                                    lxFallback: lxFallback?.stream))
                    }
                }
                if parallelCatalog {
                    group.addTask {
                        guard let pick = await parallelPick(asking, first: first, excluding: checked, deadline: deadline, lookup: lookup,
                                                            gate: looked, wakeEarly: preference == .losslessOnly && mayFindAlternate) else { return .unavailable }
                        return .ready(pick)
                    }
                }
                var startedAlternate = false
                for await event in group {
                    if case .unavailable = event, !startedAlternate, !Task.isCancelled {
                        lxFallback?.continuation.finish()
                    }
                    if case .ready(let pick) = event, !Task.isCancelled {
                        startedAlternate = true
                        group.addTask { await parallelAttempt(pick, alongside: first, deadline: deadline, cache: cache) }
                    }
                    guard case .reply(let (candidate, result, seconds), let alternateTrack) = event else { continue }
                    switch result {
                    case .success(let (stream, probe)):
                        attempts.append(MusicAttempt(candidate: candidate, outcome: .playable(probe), seconds: seconds))
                        let item = Found(candidate: candidate, stream: stream, probe: probe, order: order); order += 1
                        found.append(item)
                        // The wanted kind of audio, complete: nothing left to compare.
                        let wanted = preference.wantsLossless ? probe.format.isLossless : !probe.format.isLossless
                        if wanted && probe.completeness == .complete { group.cancelAll(); return (item, alternateTrack) }
                    case .failure(let error):
                        attempts.append(MusicAttempt(candidate: candidate, outcome: .failed(error), seconds: seconds))
                    }
                    if parallelCatalog, !startedAlternate { group.cancelAll(); return nil }
                }
                return nil
            }
            if let (winner, alternateTrack) = winner {
                let asked = Set(attempts.map(\.candidate.id)).union(excluding)
                if let alternateTrack {
                    // The matched catalog won: the cancelled first channel and the other matched catalogs stay for recovery.
                    let known = await pending(for: alternateTrack, asked: asked).queue
                    let untried = await companionChannels(after: known, lookup: lookup, done: looked.isDone, track: alternateTrack, asked: asked)
                    return selection(alternateTrack, winner, degraded: false, attempts: attempts, untried: untried)
                }
                let untried = await companionChannels(after: queue, lookup: lookup, done: looked.isDone, track: current, asked: asked)
                return selection(current, winner, degraded: false, attempts: attempts, untried: untried)
            }
            // Nothing wanted yet: once the lookup is back, or when nothing else is left to ask, the other catalogs'
            // channels join, their first choices before this catalog's fallbacks, as for a song found in every catalog.
            // The lookup stays inside the budget, so a failing song never outruns iOS's background grace (#2531).
            if !widened, !Task.isCancelled, let wider, queue.isEmpty || looked.isDone {
                widened = true
                looked.open()
                if let more = await wider.value, more.ids.count > current.ids.count {
                    current = more
                    (queue, cooling) = await pending(for: more, asked: Set(attempts.map(\.candidate.id)).union(excluding))
                }
            }
        }
        for candidate in queue {
            attempts.append(MusicAttempt(candidate: candidate, outcome: .skipped(found.isEmpty ? .timeout : .cancelled), seconds: 0))
        }
        let usable = Self.usable(found, for: preference)
        guard let best = usable.min(by: { Self.better($0, than: $1, preference: preference) }) else {
            onAttempts?(attempts)
            if !found.isEmpty { throw MusicProviderError.notLossless }
            let failures = attempts.compactMap { attempt -> MusicProviderError? in
                if case .failed(let error) = attempt.outcome { return error }
                return nil
            }
            // A channel that only ran out of requests answers again soon: say so, so the player waits rather than
            // skipping, here or in the other catalog's channels (#1309).
            if let limited = Self.soonestLimit(failures) { throw limited }
            if !channelsListed { throw MusicProviderError.noChannels }
            throw Self.summary(failures, budgetSpent: !queue.isEmpty)
        }
        let untried = await companionChannels(after: queue, lookup: widened ? nil : wider, done: looked.isDone, track: current,
                                              asked: Set(attempts.map(\.candidate.id)).union(excluding))
        return selection(current, best, degraded: preference.wantsLossless && !best.probe.format.isLossless, attempts: attempts, untried: untried)
    }

    private func parallelPick(_ track: MusicTrack, first: MusicCandidate, excluding: Set<String>, deadline: Date,
                              lookup: Task<MusicTrack?, Never>?, gate: MusicLookupGate, wakeEarly: Bool) async -> CatalogPick? {
        do { try await Task.sleep(for: Self.parallelCatalogDelay) } catch { return nil }
        func ready(_ track: MusicTrack) async -> CatalogPick? {
            guard !Task.isCancelled, deadline.timeIntervalSinceNow > 0.5 else { return nil }
            let (queue, cooling) = await pending(for: track, asked: excluding)
            for candidate in queue where candidate.platform != first.platform && !cooling.contains(candidate) {
                if await health.remaining(candidate.provider.rawValue) != 0 { return (candidate, track) }
            }
            return nil
        }
        if let known = await ready(track) { return known }
        guard let lookup else { return nil }
        if wakeEarly, !gate.isDone, deadline.timeIntervalSinceNow > 2, await hasReadyMissingCatalog(for: track),
           !Task.isCancelled, deadline.timeIntervalSinceNow > 2 { gate.openWhilePrimaryPending() }
        while !gate.isDone, deadline.timeIntervalSinceNow > 0.5 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        guard gate.isDone, let matched = await lookup.value else { return nil }
        return await ready(matched)
    }

    private func hasReadyMissingCatalog(for track: MusicTrack) async -> Bool {
        let searchable = Set(companions?.catalogs.map(\.platform) ?? [])
        for route in routes.order + [MusicRoutes.Route(.ext, .extension)] where searchable.contains(route.platform) && track.ids[route.platform] == nil {
            guard providers[route.provider]?.platforms.contains(route.platform) == true else { continue }
            let key = MusicHealth.key(route.provider.rawValue, route.platform, .resolve)
            if !(await health.failing(key)), await health.remaining(route.provider.rawValue) != 0 { return true }
        }
        return false
    }

    private func parallelAttempt(_ pick: CatalogPick, alongside first: MusicCandidate, deadline: Date, cache: MusicStreamCache) async -> WaveEvent {
        let start = Date(), candidate = pick.candidate
        guard deadline.timeIntervalSince(start) > 0.5, await health.remaining(candidate.provider.rawValue) != 0,
              !Task.isCancelled else { return .unavailable }
        Diagnostics.shared.record(.info, "music", "trying matched catalog while first channel waits")
        let result: Attempt
        if candidate.provider == first.provider, let lx = providers[candidate.provider] as? LXMusicProvider {
            guard let entry = try? await lx.resolveForParallelCatalog(candidate.songID, platform: candidate.platform, track: pick.track,
                                                                      deadline: deadline, verify: { try await playable($0, track: pick.track) }) else { return .unavailable }
            await health.record(MusicHealth.key(candidate.provider.rawValue, candidate.platform, .resolve), error: nil)
            await cache.put(candidate.id + "|" + MusicAudioQuality.lossless.rawValue, entry)
            result = (candidate, .success((entry.stream, entry.probe)), Date().timeIntervalSince(start))
        } else {
            result = await attempt(candidate, track: pick.track, quality: .lossless, timeout: deadline.timeIntervalSince(start), cache: cache)
        }
        guard case .success(let (_, probe)) = result.1, probe.format.isLossless, probe.completeness == .complete,
              Date() < deadline else { return .unavailable }
        Diagnostics.shared.record(.info, "music", "matched catalog verified lossless in \(String(format: "%.1f", result.2))s")
        return .reply(result, alternateTrack: pick.track)
    }

    /// The song's channels left untried, then the other catalogs' channels for it when the lookup is already back. A
    /// song's own channel answering after the lookup had found the song elsewhere dropped what it found: when that
    /// stream then gave no sound, the player had no other channel to move to and skipped the song (#4837).
    private func companionChannels(after untried: [MusicCandidate], lookup: Task<MusicTrack?, Never>?, done: Bool, track: MusicTrack,
                                   asked: Set<String>) async -> [MusicCandidate] {
        guard done, let lookup, let more = await lookup.value, more.ids.count > track.ids.count else { return untried }
        return untried + (await pending(for: more, asked: asked.union(untried.map(\.id)))).queue
    }

    /// The channels to ask for `track`, in the routes' order, leaving out those in `asked`: those whose channel is
    /// cooling down after failures come last, and `cooling` lists them.
    private func pending(for track: MusicTrack, asked: Set<String>) async -> (queue: [MusicCandidate], cooling: [MusicCandidate]) {
        var ready: [MusicCandidate] = [], cooling: [MusicCandidate] = []
        for candidate in candidates(for: track) where !asked.contains(candidate.id) {
            let key = MusicHealth.key(candidate.provider.rawValue, candidate.platform, .resolve)
            if await health.failing(key) { cooling.append(candidate) } else { ready.append(candidate) }
        }
        // A cooling channel is only asked when nothing else is left: one probe, after the others.
        return (ready + cooling, cooling)
    }

    /// What can play: only lossless for lossless-only; for a lossy preference, lossy streams, with
    /// lossless kept as a fallback for a channel that ignored the request.
    private static func usable(_ found: [Found], for preference: MusicQualityPreference) -> [Found] {
        switch preference {
        case .losslessOnly: return found.filter(\.probe.format.isLossless)
        case .losslessPreferred: return found
        case .high, .standard:
            let lossy = found.filter { !$0.probe.format.isLossless }
            return lossy.isEmpty ? found : lossy
        }
    }

    /// Resolves one candidate again, ignoring its cached address: for an address that stopped working.
    public func refresh(_ candidate: MusicCandidate, track: MusicTrack, preference: MusicQualityPreference,
                        cache: MusicStreamCache, requireCompleteLossless: Bool = false) async throws -> MusicPlaybackSelection {
        let quality = preference.requested
        await cache.invalidate(candidate.id + "|" + quality.rawValue)
        let (_, result, seconds) = await attempt(candidate, track: track, quality: quality, timeout: budget, cache: cache,
                                                requireCompleteLossless: requireCompleteLossless)
        switch result {
        case .success(let (stream, probe)):
            if preference == .losslessOnly, !probe.format.isLossless { throw MusicProviderError.notLossless }
            let attempt = MusicAttempt(candidate: candidate, outcome: .playable(probe), seconds: seconds)
            return MusicPlaybackSelection(track: track, candidate: candidate, stream: stream, probe: probe,
                                          degraded: preference.wantsLossless && !probe.format.isLossless, attempts: [attempt], untried: [])
        case .failure(let error): throw error
        }
    }

    private func selection(_ track: MusicTrack, _ found: Found, degraded: Bool, attempts: [MusicAttempt], untried: [MusicCandidate]) -> MusicPlaybackSelection {
        MusicPlaybackSelection(track: track, candidate: found.candidate, stream: found.stream, probe: found.probe,
                               degraded: degraded, attempts: attempts, untried: untried)
    }

    /// Complete first, then the kind of audio asked for, then the best within it, then what answered first.
    private static func better(_ a: Found, than b: Found, preference: MusicQualityPreference) -> Bool {
        func key(_ found: Found) -> [Int] {
            let format = found.probe.format
            let complete = found.probe.completeness == .complete ? 0 : 1
            switch preference {
            case .losslessPreferred, .losslessOnly:
                return [complete, format.isLossless ? 0 : 1,
                        -(format.bitDepth ?? 0), -(format.sampleRate ?? 0), -(format.bitrate ?? 0), found.order]
            case .high:
                return [complete, format.isLossless ? 1 : 0,
                        -(format.bitrate ?? 0), -(format.sampleRate ?? 0), found.order]
            case .standard:
                // The lightest stream wins, and one whose rate the header stated beats an unknown one.
                return [complete, format.isLossless ? 1 : 0, format.bitrate == nil ? 1 : 0, format.bitrate ?? 0, found.order]
            }
        }
        return key(a).lexicographicallyPrecedes(key(b))
    }

    /// The failure that best explains why nothing played.
    /// The rate limit that ends first among `errors`, or nil when no channel was limited.
    static func soonestLimit(_ errors: [MusicProviderError]) -> MusicProviderError? {
        let limits = errors.compactMap { error -> Date?? in
            if case .rateLimited(let until) = error { return .some(until) }
            return nil
        }
        guard !limits.isEmpty else { return nil }
        return .rateLimited(until: limits.compactMap { $0 }.min())
    }

    static func summary(_ errors: [MusicProviderError], budgetSpent: Bool) -> MusicProviderError {
        let ranked: [(MusicProviderError) -> Bool] = [
            { if case .network = $0 { true } else { false } },
            { if case .rateLimited = $0 { true } else { false } },
            { $0 == .upstreamRisk }, { $0 == .authRequired },
            { if case .preview = $0 { true } else { false } },
            { if case .differentRecording = $0 { true } else { false } },
            { if case .unsupportedFormat = $0 { true } else { false } },
            { $0 == .timeout }, { if case .invalidResponse = $0 { true } else { false } },
        ]
        for matches in ranked { if let error = errors.first(where: matches) { return error } }
        return budgetSpent ? .timeout : .noResource
    }

    private func attempt(_ candidate: MusicCandidate, track: MusicTrack, quality: MusicAudioQuality, timeout: TimeInterval,
                         cache: MusicStreamCache, hedgeSlowLX: Bool = false, lxFallback: AsyncStream<Void>? = nil,
                         requireCompleteLossless: Bool = false) async -> Attempt {
        let start = Date()
        // Each quality gets its own address: a lossless resolution is no stand-in for a 128 kbps request.
        let cacheKey = candidate.id + "|" + quality.rawValue
        if !requireCompleteLossless, let cached = await cache.get(cacheKey) { return (candidate, .success((cached.stream, cached.probe)), 0) }
        let key = MusicHealth.key(candidate.provider.rawValue, candidate.platform, .resolve)
        do {
            guard let provider = providers[candidate.provider] else { throw MusicProviderError.authRequired }
            let deadline = start.addingTimeInterval(timeout)
            let checked: MusicStreamCache.Entry?
            if hedgeSlowLX || lxFallback != nil, let lx = provider as? LXMusicProvider {
                checked = try await lx.resolveForForegroundPlayback(candidate.songID, platform: candidate.platform, track: track,
                                                                    deadline: deadline, quality: quality, fallbackSignal: lxFallback) { stream in
                    await health.record(key, error: nil)
                    return try await playable(stream, track: track, requireCompleteLossless: requireCompleteLossless)
                }
            } else {
                checked = nil
            }
            var stream: ResolvedMusicStream
            var probe: MusicProbeResult
            if let checked {
                stream = checked.stream; probe = checked.probe
            } else {
                stream = try await MusicHTTP.withTimeout(min(8, timeout)) {
                    try await provider.resolve(candidate.songID, platform: candidate.platform, track: track, quality: quality)
                }
                await health.record(key, error: nil)
                // An address that doesn't play is the source's, not the channel's: a channel of several sources (LX
                // Music) is asked again without it. A song only LX sources find (Jay Chou's, which NetEase, Kuwo and
                // Migu don't carry) otherwise failed whenever the first source's server was down or gave a preview.
                var skipped: Set<String> = []
                while true {
                    do {
                        probe = try await playable(stream, track: track, requireCompleteLossless: requireCompleteLossless)
                        break
                    } catch {
                        let failure = MusicProviderError(error)
                        guard let alternatives = provider as? any MusicStreamAlternatives, let upstream = stream.upstream,
                              failure != .cancelled, deadline.timeIntervalSinceNow > 1 else { throw failure }
                        skipped.insert(upstream)
                        Diagnostics.shared.record(.info, "music", "\(candidate.provider.rawValue) \(candidate.platform.rawValue) \(upstream) unplayable: \(failure.detail)")
                        let left = deadline.timeIntervalSinceNow, tried = skipped
                        // No source left, or none answers: the address that didn't play is the reason.
                        guard let next = try? await MusicHTTP.withTimeout(min(8, left), {
                            try await alternatives.resolve(candidate.songID, platform: candidate.platform, track: track, quality: quality, skipping: tried)
                        }) else { throw failure }
                        stream = next
                    }
                }
            }
            await cache.put(cacheKey, .init(stream: stream, probe: probe))
            Diagnostics.shared.record(.info, "music", "\(candidate.provider.rawValue) \(candidate.platform.rawValue) host=\(stream.url.host() ?? "-") \(probe.format.label) \(probe.completeness.rawValue) in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
            return (candidate, .success((stream, probe)), Date().timeIntervalSince(start))
        } catch {
            let failure = MusicProviderError(error)
            if failure != .cancelled { await health.record(key, error: failure) }
            Diagnostics.shared.record(.info, "music", "\(candidate.provider.rawValue) \(candidate.platform.rawValue) failed: \(failure.detail)")
            return (candidate, .failure(failure), Date().timeIntervalSince(start))
        }
    }

    /// What `stream` serves, when it is the whole song.
    private func playable(_ stream: ResolvedMusicStream, track: MusicTrack, requireCompleteLossless: Bool = false) async throws -> MusicProbeResult {
        let probe = try await prober.probe(stream, expected: track.duration)
        if probe.completeness == .preview { throw MusicProviderError.preview(probe.duration ?? 0) }
        if let expected = track.duration, let duration = probe.duration, duration > expected + MusicMatching.durationTolerance(expected) {
            throw MusicProviderError.differentRecording(duration)
        }
        // A stream of unknown length is passed over only when the song's own length is known: without it no probe is
        // ever complete, and the song could not recover at all.
        if requireCompleteLossless, !probe.format.isLossless || (probe.completeness != .complete && track.duration != nil) {
            throw MusicProviderError.notLossless
        }
        return probe
    }
}

/// A lookup running beside the channels: told to start before its delay is up, and whether it has finished, both
/// read without waiting for it. Once the first channel has answered, an early start no longer opens it.
final class MusicLookupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false, done = false, primaryFinished = false
    func open() { lock.withLock { opened = true } }
    func finishPrimary() { lock.withLock { primaryFinished = true } }
    func openWhilePrimaryPending() { lock.withLock { if !primaryFinished { opened = true } } }
    var isOpen: Bool { lock.withLock { opened } }
    func markDone() { lock.withLock { done = true } }
    var isDone: Bool { lock.withLock { done } }
}

/// Looks a track up in the catalogs that did not list it, by title and first artist, and joins
/// an entry only when `MusicMatching.sameRecording` holds: title, artist, version, and length or album.
public struct MusicCompanionFinder: Sendable {
    let catalogs: [any MusicCatalogSource]
    public init(catalogs: [any MusicCatalogSource]) { self.catalogs = catalogs }

    public func find(_ track: MusicTrack, timeout: TimeInterval = 6) async -> MusicTrack? {
        let missing = catalogs.filter { track.ids[$0.platform] == nil }
        guard !missing.isEmpty, timeout > 0.5 else { return nil }
        let query = ([track.title] + track.artists.prefix(1)).joined(separator: " ")
        let answers = await withTaskGroup(of: (Int, [MusicTrack]?).self) { group in
            for (index, catalog) in missing.enumerated() {
                group.addTask { (index, try? await MusicHTTP.withTimeout(timeout) { try await catalog.search(query, page: 1) }) }
            }
            var found: [Int: [MusicTrack]] = [:]
            for await (index, results) in group { if let results { found[index] = results } }
            return found
        }
        var wider = track
        for (index, catalog) in missing.enumerated() {
            guard let results = answers[index] else { continue }
            if catalog.platform == .spider {
                // A source lists no lengths or albums to check: the title, artist and version have to do. The listener
                // chose these sources, and they are asked last.
                guard let match = results.first(where: { MusicMatching.sameSong(wider, $0) }), let id = match.ids[.spider] else { continue }
                wider.ids[.spider] = id
                Diagnostics.shared.record(.info, "music", "companion spider found by title and artist")
                continue
            }
            guard let match = results.first(where: { MusicMatching.sameRecording(wider, $0) != nil }) else { continue }
            wider = MusicMatching.merge([[wider], [match]]).first ?? wider
            Diagnostics.shared.record(.info, "music", "companion \(catalog.platform.rawValue) found: \(wider.evidence.joined(separator: ","))")
        }
        return wider.ids.count > track.ids.count ? wider : nil
    }
}

/// Whether music plays again after an alarm, a call or Siri took the sound (#803). Music the system paused for the
/// interruption plays again when the system says it may, as in Music; music the viewer paused, or that stopped for
/// another reason long before (headphones pulled out), stays paused.
public struct MusicInterruption: Sendable {
    private var resumes = false
    private var systemPausedAt: Date?
    public init() {}

    /// The player stopped without the viewer pausing it. An interruption's own pause can arrive just before its notice.
    public mutating func systemPaused(now: Date = Date()) { systemPausedAt = now }
    /// The viewer paused: nothing plays again by itself.
    public mutating func viewerPaused() { resumes = false; systemPausedAt = nil }

    public mutating func began(playing: Bool, now: Date = Date()) {
        resumes = playing || systemPausedAt.map { now.timeIntervalSince($0) < 3 } == true
    }

    /// True when playback should start again; `paused` is whether it is still paused now.
    public mutating func ended(shouldResume: Bool, paused: Bool) -> Bool {
        defer { resumes = false }
        return resumes && shouldResume && paused
    }
}

/// What to do when playback of a selection fails: re-resolve the same channel once (its address
/// may have expired), then move to a channel not tried yet, with at most two resolutions per
/// recovery; then stop and offer Retry.
public struct MusicRecovery: Sendable {
    public enum Step: Equatable, Sendable {
        case refresh(MusicCandidate)
        case switchTo(MusicCandidate)
        case giveUp
    }
    public private(set) var resolvesLeft: Int
    private var refreshed: Set<String> = []
    public init(resolves: Int = 2) { resolvesLeft = resolves }

    public mutating func next(failed: MusicCandidate, untried: [MusicCandidate]) -> Step {
        guard resolvesLeft > 0 else { return .giveUp }
        resolvesLeft -= 1
        if !refreshed.contains(failed.id) { refreshed.insert(failed.id); return .refresh(failed) }
        if let next = untried.first(where: { !refreshed.contains($0.id) }) { refreshed.insert(next.id); return .switchTo(next) }
        return .giveUp
    }

    /// Whether playback may continue where it was on another stream: only when both are the same
    /// length within tolerance, since a different version must not take over at the same second.
    public static func canResume(from previous: MusicProbeResult, to next: MusicProbeResult) -> Bool {
        guard let a = previous.duration, let b = next.duration else { return false }
        return abs(a - b) <= MusicMatching.durationTolerance(max(a, b))
    }

    /// Whether another channel's stream may take over at `seconds`: before playback has started
    /// (`seconds < 1`) there is no mid-song position to preserve, so any playable stream starts
    /// cleanly from 0 even when a probe left its duration unknown (#2531).
    public static func canContinue(at seconds: Double, from previous: MusicProbeResult, to next: MusicProbeResult) -> Bool {
        seconds < 1 || canResume(from: previous, to: next)
    }
}
