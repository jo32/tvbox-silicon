import AudioToolbox
import Foundation

/// What a file AVPlayer can't open (MKV, AVI, FLV, ...) becomes for it: which streams are copied and which
/// converted, where the HLS segments begin, and the playlists that describe them. Copying is the rule, since
/// it costs almost nothing and keeps the picture as it was; only what Apple devices can't decode is converted.
/// Times are microseconds of the file's own clock. Docs/mkv-playback-plan.md has the whole design.
struct RemuxPlan: Sendable, Equatable {
    struct Stream: Sendable, Equatable {
        enum Kind: Sendable { case video, audio, subtitle, other }
        var index: Int
        var kind: Kind
        /// FFmpeg's codec name.
        var codec: String
        var profile = -99, level = -99
        var width = 0, height = 0, bitDepth = 8
        /// 420, 422 or 444; 0 when unknown.
        var chroma = 420
        var frameRate = 0.0
        /// FFmpeg's AVColorTransferCharacteristic: 16 is PQ, 18 is HLG.
        var colorTransfer = 2
        var doviProfile = -1, doviCompatibility = -1
        /// The container declares no Dolby Vision (`TVMStream.doviUndeclared`): the profile was read from the picture.
        var doviUndeclared = false
        /// Dolby Vision 7's enhancement layer, as its first RPU says (`TVMStream.doviEnhancement`): 2 full (FEL), 1
        /// minimal (MEL), 0 unknown.
        var doviEnhancement = 0
        /// Dolby Vision 7 whose enhancement layer is a stream of its own (`TVMStream.doviSeparateLayer`): a UHD Blu-ray's
        /// PID 0x1015, a second track. This stream is the base layer, with no RPUs of its own, so it plays as HDR10.
        var doviSeparateLayer = false
        /// The Dolby Vision profile of the source the picture comes from: the stream's record, or 7 for a base layer
        /// whose enhancement layer is a stream of its own; -1 when none.
        var dolbyVisionProfile: Int { doviProfile > 0 ? doviProfile : doviSeparateLayer ? 7 : -1 }
        /// x264's intra refresh: its keyframes are recovery points, where AVPlayer can't start a segment.
        var intraRefresh = false
        /// Two fields to each frame, a moment apart (broadcast 1080i).
        var interlaced = false
        var sampleRate = 0, channels = 0
        var bitRate: Int64 = 0
        var language = "", title = ""
        var isDefault = false, isForced = false, isText = false
        /// The container's id for it: a transport stream's PID, by which a Blu-ray playlist names its language.
        var pid = 0
        /// Dolby Atmos in E-AC-3 (JOC): FFmpeg's decoder names it with profile 30 (AV_PROFILE_EAC3_DDP_ATMOS) while
        /// it probes. The track is copied as is; FFmpeg's muxer writes the JOC flag into its dec3 box itself.
        var isAtmos: Bool { kind == .audio && codec == "eac3" && profile == 30 }
        /// Lossless sound with objects or heights: TrueHD Atmos (AV_PROFILE_TRUEHD_ATMOS, 30 as well) and DTS:X (61, and
        /// 62 for IMAX Enhanced). FFmpeg decodes its 5.1 or 7.1 alone (`ObjectAudio`).
        var hasLosslessObjects: Bool { kind == .audio && (codec == "truehd" && profile == 30 || codec == "dts" && [61, 62].contains(profile)) }
    }
    enum Mode: Int32, Sendable { case copy = 0, aac = 1, h264 = 2, hevc = 3, flac = 4 }
    /// How copied HEVC keeps its Dolby Vision configuration. `profile81`: profile 7 rewritten as 8.1, on an hvc1 entry
    /// as profile 8 is (`tvm_dovi_unit_p81`).
    enum DolbyVision: Int32, Sendable { case drop = 0, hvc1 = 1, dvh1 = 2, profile81 = 3 }
    struct Track: Sendable, Equatable {
        var stream: Stream
        var mode: Mode = .copy
        var bitRate = 0
        var channels = 0
        var dolbyVision: DolbyVision = .drop
        /// Converted HDR video becomes SDR (BT.709), for a device that doesn't show HDR.
        var toneMap = false
        /// The size converted video is made at; 0 keeps the stream's.
        var width = 0, height = 0
        var kind: Stream.Kind { stream.kind }
        /// An AV1 picture the device doesn't decode in hardware as it is, which `videoTrack` converts.
        var convertsAV1: Bool { stream.kind == .video && stream.codec == "av1" && mode != .copy }
    }
    /// What the device decodes and encodes in hardware.
    struct Device: Sendable {
        var hevc = true, av1 = false, hevcEncoder = true
        /// Whether AVPlayer plays HDR here. Without it, it refuses every HDR variant of an HLS stream ("cannot be
        /// played on the device"), although it tone maps the same picture in a plain file.
        var hdr = true
        /// Whether it plays Dolby Vision 5 as well; without it, that is converted to SDR.
        var dolbyVision = true
        /// The largest picture tone mapping makes, which costs the CPU by the pixel; 0 for no limit.
        var toneMapWidth = 0, toneMapHeight = 0
        /// Whether the player draws bitmap subtitles (PGS, VobSub) itself, so they are offered as (empty) renditions.
        var bitmapSubtitles = false
        /// Whether a repackaged live picture that is interlaced is deinterlaced: AVPlayer on an iPhone, iPad or Apple
        /// TV shows both fields woven (a double picture where anything moves); a Mac deinterlaces it itself.
        var deinterlace = false
        /// Whether sound that is lossless in the file is converted to FLAC, with every channel, rather than to AAC.
        var losslessSound = true
    }

    /// The video track first, then the audio, then the text subtitles.
    var tracks: [Track]
    /// Segment `k` runs from `bounds[k]` to `bounds[k + 1]`.
    var bounds: [Int64]
    /// The size of the file, for the bit rate the master playlist declares.
    var size: Int64 = 0
    var segments: Int { bounds.count - 1 }
    /// Every segment begins at one of the file's own keyframes (`segmentBounds` cut at its index), so a trick-play
    /// playlist can name the segments themselves rather than byte ranges inside them.
    var keyAligned = false

    /// Bitmap subtitles the player draws itself (#576 M3): Blu-ray PGS and DVD VobSub, by FFmpeg's names.
    static let bitmapCodecs: Set<String> = ["hdmv_pgs_subtitle", "dvd_subtitle"]
    /// Copied audio: what every Apple device decodes inside fragmented MP4. MP3 and Opus are not among them.
    static let copiedAudio: Set<String> = ["aac", "ac3", "eac3", "flac", "alac"]
    /// AAC profiles AVPlayer decodes (LC, HE, HE v2; FFmpeg's numbers), and unknown.
    static let copiedAAC: Set<Int> = [-99, 1, 4, 28]

    /// Subtitle files from beside the video, as text subtitles after the file's own. Their cues aren't the
    /// file's, so their tracks name no stream. The first is the default when the file has no subtitles: it was
    /// put there to be read. Returns the tracks' indices.
    mutating func addSubtitles(_ files: [SubtitleFile.Track]) -> [Int] {
        let first = tracks.count, unsubtitled = !tracks.contains { $0.kind == .subtitle }
        for (number, file) in files.enumerated() {
            // HLS wants a BCP 47 tag; a source's "简体" would make the playlist invalid.
            let language = file.language.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*/) != nil ? file.language : ""
            tracks.append(Track(stream: Stream(index: -1, kind: .subtitle, codec: "external", language: language, title: file.name,
                                               isDefault: unsubtitled && number == 0, isText: true)))
        }
        return Array(first..<tracks.count)
    }

    /// Translated twins of subtitle tracks (`SubtitleTranslation.sources`), after the others. Like a subtitle file's,
    /// their tracks name no stream. Returns their indices.
    mutating func addTranslations(_ sources: [(track: Int, language: Locale.Language)], target: Locale.Language) -> [Int] {
        let first = tracks.count
        for source in sources {
            tracks.append(Track(stream: Stream(index: -1, kind: .subtitle, codec: SubtitleTranslation.codec, language: target.minimalIdentifier,
                                               title: SubtitleTranslation.name(target: target, source: source.language), isText: true)))
        }
        return Array(first..<tracks.count)
    }

    /// The cues of a subtitle file that segment `index` carries: every cue on screen at some time within it, with its
    /// whole timing (RFC 8216 §3.5), so a seek into the middle of a long line still shows it. A cue crossing a
    /// boundary is in both segments; AVPlayer shows it once. The first and last segments take those before and after
    /// the picture too.
    func cues(_ cues: [Cue], segment index: Int) -> [Cue] {
        cues.filter { cue in
            let end = max(cue.end, cue.start + 1_000)
            return (index == 0 || end > bounds[index]) && (index == segments - 1 || cue.start < bounds[index + 1])
        }
    }

    /// Cues read so far joined by more: the same packet read twice (a segment made again, a look back before a seek)
    /// counts once. In order of start.
    static func merged(_ known: [Cue], _ more: [Cue]) -> [Cue] {
        guard !more.isEmpty else { return known }
        struct Key: Hashable { let start: Int64, text: String }
        var seen = Set(known.map { Key(start: $0.start, text: $0.text) })
        var all = known
        for cue in more where seen.insert(Key(start: cue.start, text: cue.text)).inserted { all.append(cue) }
        return all.sorted { $0.start < $1.start }
    }

    /// The most subtitle tracks offered. Streaming services' files name thirty or more languages, in no useful order: at
    /// 16, one of those lost its Chinese ones, which came near the end (#9595).
    static let subtitleLimit = 64

    static func make(streams: [Stream], keyframes: [Int64], start: Int64, duration: Int64, size: Int64, device: Device) -> RemuxPlan? {
        guard duration > 0, let video = streams.first(where: { $0.kind == .video && $0.width > 0 && $0.height > 0 }) else { return nil }
        var tracks = [videoTrack(video, device: device)]
        // A sound FFmpeg can't name ("none": a codec it doesn't know, such as some Matroska files' first track) can be
        // neither copied nor decoded to AAC; planned anyway, it failed every segment and nothing played (#4832).
        tracks += streams.filter { $0.kind == .audio && $0.channels > 0 && $0.codec != "none" }.prefix(8).map { audioTrack($0, lossless: device.losslessSound) }
        tracks += streams.filter { $0.kind == .subtitle && ($0.isText || device.bitmapSubtitles && bitmapCodecs.contains($0.codec)) }
            .prefix(subtitleLimit).map { Track(stream: $0) }
        let bounds = segmentBounds(keyframes: keyframes, start: start, duration: duration, copied: tracks[0].mode == .copy)
        var plan = RemuxPlan(tracks: tracks, bounds: bounds, size: size)
        plan.keyAligned = startsAtKeyframes(keyframes: keyframes, start: start, duration: duration)
        return plan
    }

    static func videoTrack(_ stream: Stream, device: Device) -> Track {
        var track = Track(stream: stream)
        let plain = stream.chroma == 420 || stream.chroma == 0
        // Dolby Vision 5 has no HDR10 picture to map: its frames are reshaped into one first (`tvm_compose`), whatever
        // transfer the stream names (often none). It no longer counts as HDR, nor as Dolby Vision.
        let vision5 = stream.doviProfile == 5 && (!device.hdr || !device.dolbyVision)
        if !device.hdr && [16, 18].contains(stream.colorTransfer) || vision5 {
            track.mode = device.hevcEncoder ? .hevc : .h264
            track.toneMap = true
            var sized = stream
            if device.toneMapWidth > 0, stream.width > device.toneMapWidth || stream.height > device.toneMapHeight {
                let scale = min(Double(device.toneMapWidth) / Double(stream.width), Double(device.toneMapHeight) / Double(stream.height))
                (track.width, track.height) = (Int(Double(stream.width) * scale / 2) * 2, Int(Double(stream.height) * scale / 2) * 2)
                (sized.width, sized.height) = (track.width, track.height)
            }
            track.bitRate = videoBitRate(sized, hevc: track.mode == .hevc)
            return track
        }
        switch stream.codec {
        case "h264" where stream.bitDepth <= 8 && plain && !stream.intraRefresh: return track
        case "hevc" where device.hevc && stream.bitDepth <= 10 && plain:
            // Profile 5 is Dolby Vision alone; 8 has an HDR10 (or SDR, HLG) base. 7 adds an enhancement layer to an
            // HDR10 base, which Apple devices don't decode: without it, it is 8.1. Others keep their base only.
            // A base layer whose enhancement layer, RPUs included, is a stream of its own has nothing to make 8.1 of.
            track.dolbyVision = stream.doviSeparateLayer ? .drop : stream.doviProfile == 5 ? .dvh1 : stream.doviProfile == 8 ? .hvc1
                : stream.doviProfile == 7 ? .profile81 : .drop
            return track
        case "av1" where device.av1 && stream.bitDepth <= 10 && plain: return track
        default: break
        }
        let deep = stream.bitDepth > 8 || [16, 18].contains(stream.colorTransfer)
        track.mode = deep && device.hevcEncoder ? .hevc : .h264
        track.bitRate = videoBitRate(stream, hevc: track.mode == .hevc)
        return track
    }

    /// Enough for the picture at its size and rate, never much above the original's.
    static func videoBitRate(_ stream: Stream, hevc: Bool) -> Int {
        let rate = stream.frameRate > 0 ? min(stream.frameRate, 60) : 30
        var bits = Double(stream.width * stream.height) * rate * (hevc ? 0.07 : 0.1)
        if stream.bitRate > 0 { bits = min(bits, Double(stream.bitRate) * 1.2) }
        return Int(min(max(bits, 1_500_000), 40_000_000))
    }

    /// Sound no Apple device decodes is converted. What is lossless in the file (TrueHD, DTS-HD Master Audio, LPCM)
    /// becomes FLAC, which is lossless too and keeps 7.1 as 7.1; the rest becomes AAC, of 5.1 at most.
    static func audioTrack(_ stream: Stream, surround: Bool = surroundAAC, lossless: Bool = true) -> Track {
        var track = Track(stream: stream)
        if copiedAudio.contains(stream.codec), stream.channels <= 8, stream.codec != "aac" || copiedAAC.contains(stream.profile) { return track }
        if lossless, isLossless(stream), [1, 2, 6, 8].contains(stream.channels) {
            track.mode = .flac
            track.channels = stream.channels
            // About what 24 bits at 48 kHz pack down to, for the playlist's bit rate.
            track.bitRate = stream.channels * 700_000
            return track
        }
        track.mode = .aac
        track.channels = stream.channels > 2 ? (surround ? 6 : 2) : max(1, stream.channels)
        track.bitRate = track.channels == 6 ? 384_000 : track.channels == 2 ? 160_000 : 96_000
        return track
    }

    /// FFmpeg's names of the lossless sound it decodes here; DTS is lossless as DTS-HD Master Audio and DTS:X (its
    /// profiles 60 to 62).
    static func isLossless(_ stream: Stream) -> Bool {
        if stream.codec == "dts" { return (60...62).contains(stream.profile) }
        return ["truehd", "mlp", "wmalossless"].contains(stream.codec) || stream.codec.hasPrefix("pcm_")
    }

    /// Whether the system's AAC encoder takes 5.1. iOS 17's refuses it ("fmt?"), which failed every DTS and TrueHD
    /// file there (#1299); those get stereo instead. Asked once: setting up a converter takes microseconds.
    static let surroundAAC: Bool = {
        var input = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
                                                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                                mBytesPerPacket: 12, mFramesPerPacket: 1, mBytesPerFrame: 12, mChannelsPerFrame: 6,
                                                mBitsPerChannel: 16, mReserved: 0)
        var output = AudioStreamBasicDescription()
        output.mSampleRate = 48000; output.mFormatID = kAudioFormatMPEG4AAC; output.mChannelsPerFrame = 6
        var converter: AudioConverterRef?
        guard AudioConverterNew(&input, &output, &converter) == noErr, let converter else { return false }
        AudioConverterDispose(converter)
        return true
    }()

    /// Segments from keyframe to keyframe, at least 4 s long, when the file's index lists them all. A file
    /// whose index is missing or stops early (FLV, MPEG, a Matroska file without Cues) gets even segments: a
    /// copied one then runs from its first keyframe to the next segment's, and is long enough to hold one.
    static func segmentBounds(keyframes: [Int64], start: Int64, duration: Int64, copied: Bool) -> [Int64] {
        let end = start + duration
        let keys = keyframes.filter { $0 < end }
        let widest = zip(keys.dropFirst(), keys).map { $0 - $1 }.max() ?? 0
        var bounds: [Int64]
        if startsAtKeyframes(keyframes: keyframes, start: start, duration: duration) {
            bounds = [keys[0]]
            for key in keys.dropFirst() where key - bounds[bounds.count - 1] >= 4_000_000 { bounds.append(key) }
        } else {
            let step = copied ? min(max(keys.count > 1 ? widest * 3 / 2 : 10_000_000, 6_000_000), 12_000_000) : 6_000_000
            bounds = Array(stride(from: start, to: end, by: Int(step)))
        }
        // A last moment of picture joins the segment before it.
        if bounds.count > 1, end - bounds[bounds.count - 1] < 2_000_000 { bounds.removeLast() }
        return bounds + [end]
    }

    /// The widest gap between two keyframes an index can have and still list them all: TVMedia's `MAXGOP`. A wider one
    /// is the few keyframes FFmpeg read while opening a file without an index, such as a Blu-ray disc image's MPEG
    /// transport stream (four or six for a 45-minute title: some at the start, one near the end). Taken for a full
    /// index, they made the whole title one segment, and a resume at 14 minutes read the 1.7 GB before it first.
    static let widestIndexGap: Int64 = 60_000_000

    /// Whether the file's index lists keyframes up to its end. `segmentBounds` then cuts at them, so every segment
    /// begins with one; otherwise it cuts even segments, which begin wherever the stride falls.
    static func startsAtKeyframes(keyframes: [Int64], start: Int64, duration: Int64) -> Bool {
        let end = start + duration
        let keys = keyframes.filter { $0 < end }
        let widest = zip(keys.dropFirst(), keys).map { $0 - $1 }.max() ?? 0
        let slack = max(3 * widest, min(30_000_000, duration / 4))
        guard keys.count > 1, let last = keys.last, last >= end - slack, widest <= widestIndexGap else { return false }
        return true
    }

    // MARK: - Playlists

    var defaultAudio: Int? {
        let audio = tracks.indices.filter { tracks[$0].kind == .audio }
        return audio.first { tracks[$0].stream.isDefault } ?? audio.first
    }

    /// The master playlist. `codecs` holds each track's codec string where it is known, from its initialization
    /// segment; `supplemental` the Dolby Vision one of a profile 8 picture.
    func masterPlaylist(codecs: [Int: String], supplemental: String? = nil, fastForward: Bool = false) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        var names = Set<String>()
        func unique(_ name: String) -> String {
            var value = name, number = 2
            while names.contains(value) { value = "\(name) (\(number))"; number += 1 }
            names.insert(value)
            return value
        }
        let audio = tracks.indices.filter { tracks[$0].kind == .audio }
        for index in audio {
            let track = tracks[index]
            var attributes = ["TYPE=AUDIO", "GROUP-ID=\"audio\"", "NAME=\"\(quoted(unique(Self.displayName(track))))\""]
            if let language = Self.languageTag(track.stream.language) { attributes.append("LANGUAGE=\"\(language)\"") }
            attributes += ["DEFAULT=\(index == defaultAudio ? "YES" : "NO")", "AUTOSELECT=YES",
                           "CHANNELS=\"\(Self.channels(track))\"", "URI=\"\(index).m3u8\""]
            lines.append("#EXT-X-MEDIA:" + attributes.joined(separator: ","))
        }
        names.removeAll()
        let subtitles = tracks.indices.filter { tracks[$0].kind == .subtitle }
        for index in subtitles {
            let stream = tracks[index].stream
            var attributes = ["TYPE=SUBTITLES", "GROUP-ID=\"subtitles\"", "NAME=\"\(quoted(unique(Self.displayName(tracks[index]))))\""]
            if let language = Self.languageTag(stream.language) { attributes.append("LANGUAGE=\"\(language)\"") }
            // A translation is made only for someone who picks it, never by AVPlayer's own choice.
            let automatic = stream.codec != SubtitleTranslation.codec
            attributes += ["DEFAULT=\(stream.isDefault && !stream.isForced ? "YES" : "NO")", "AUTOSELECT=\(automatic ? "YES" : "NO")",
                           "FORCED=\(stream.isForced ? "YES" : "NO")", "URI=\"\(index).m3u8\""]
            lines.append("#EXT-X-MEDIA:" + attributes.joined(separator: ","))
        }
        let video = tracks[0]
        var attributes = ["BANDWIDTH=\(bandwidth(peak: true))", "AVERAGE-BANDWIDTH=\(bandwidth(peak: false))"]
        if let videoCodec = codecs[0] {
            var list = [videoCodec]
            for index in audio { if let codec = codecs[index], !list.contains(codec) { list.append(codec) } }
            if audio.allSatisfy({ codecs[$0] != nil }) { attributes.append("CODECS=\"\(list.joined(separator: ","))\"") }
            if let supplemental { attributes.append("SUPPLEMENTAL-CODECS=\"\(supplemental)\"") }
        }
        let resolution = video.width > 0 ? "\(video.width)x\(video.height)" : "\(video.stream.width)x\(video.stream.height)"
        attributes.append("RESOLUTION=" + resolution)
        if video.stream.frameRate > 0 { attributes.append(String(format: "FRAME-RATE=%.3f", video.stream.frameRate)) }
        attributes.append("VIDEO-RANGE=\(videoRange)")
        if !audio.isEmpty { attributes.append("AUDIO=\"audio\"") }
        if !subtitles.isEmpty { attributes.append("SUBTITLES=\"subtitles\"") }
        attributes.append("CLOSED-CAPTIONS=NONE")
        lines.append("#EXT-X-STREAM-INF:" + attributes.joined(separator: ","))
        lines.append("0.m3u8")
        // Trick play (RFC 8216 §4.3.4.3): AVPlayer scans a stream above 2× only when its master names an I-frame
        // playlist, which is what `canPlayFastForward` reports; without one the player holds the speed at 2×
        // (`PlaybackSpeed.withoutFastForward`, #2550, #2679).
        if fastForward, iFramePlaylist() != nil, let videoCodec = codecs[0] {
            lines.append("#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=\(bandwidth(peak: true)),CODECS=\"\(videoCodec)\","
                         + "RESOLUTION=\(resolution),URI=\"\(Self.iFramesName)\"")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// What a master playlist tells AVPlayer about the picture: its CODECS, SUPPLEMENTAL-CODECS, RESOLUTION,
    /// FRAME-RATE and VIDEO-RANGE, as written. AVPlayer can refuse a stream on these alone, before it loads a
    /// segment (CoreMedia -4 on Dolby Vision 4K 60 fps files, #769), so a failure report carries them.
    static func variantSummary(_ master: String) -> String? {
        let tag = "#EXT-X-STREAM-INF:"
        guard let line = master.split(separator: "\n").first(where: { $0.hasPrefix(tag) }) else { return nil }
        let kept: Set<Substring> = ["CODECS", "SUPPLEMENTAL-CODECS", "RESOLUTION", "FRAME-RATE", "VIDEO-RANGE"]
        var parts: [String] = []
        var rest = line.dropFirst(tag.count)
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals]
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"", let close = rest.dropFirst().firstIndex(of: "\"") {
                value = rest[...close]; rest = rest[rest.index(after: close)...]
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                value = rest[..<end]; rest = rest[end...]
            }
            if rest.first == "," { rest = rest.dropFirst() }
            if kept.contains(name) { parts.append("\(name)=\(value)") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }

    /// The NAME each subtitle track has in the master playlist, by track: its AVPlayer option's title (its
    /// `displayName` is its language's name). Named as `masterPlaylist` names them.
    func subtitleNames() -> [Int: String] { names(of: .subtitle) }

    /// The NAME each audio or subtitle track has in the master playlist, by track.
    func names(of kind: Stream.Kind) -> [Int: String] {
        var names = Set<String>(), result: [Int: String] = [:]
        for index in tracks.indices where tracks[index].kind == kind {
            let name = Self.displayName(tracks[index])
            var value = name, number = 2
            while names.contains(value) { value = "\(name) (\(number))"; number += 1 }
            names.insert(value)
            result[index] = quoted(value)
        }
        return result
    }

    /// The name the I-frame playlist is served under, beside `master.m3u8`: `iframes-0` with `.m3u8`.
    static let iFramesBase = "iframes-0"
    static var iFramesName: String { iFramesBase + ".m3u8" }

    /// The segments as a trick-play playlist: each begins at a keyframe, so AVPlayer may jump between them above 2×
    /// instead of scanning a stream it can't fast forward (#2550, #2679). Nil unless the segments were cut at the
    /// file's own keyframes and the picture is copied as it is.
    ///
    /// RFC 8216 asks an I-frame playlist's segments to hold a single frame; these hold a whole segment, which is what
    /// the repackager has without reading the file's sample tables. Whether AVPlayer takes them as they are is exactly
    /// what `qaIFramePlaylist` exists to measure — it is not claimed here. The segments are fragments, so the
    /// playlist names the picture's initialization segment, as its media playlist does.
    func iFramePlaylist() -> String? {
        guard keyAligned, let video = tracks.first, video.kind == .video, video.mode == .copy else { return nil }
        let durations = (0..<segments).map { Double(bounds[$0 + 1] - bounds[$0]) / 1_000_000 }
        let target = Int((durations.max() ?? 1).rounded(.up))
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(max(1, target))",
                     "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS",
                     "#EXT-X-I-FRAMES-ONLY", "#EXT-X-MAP:URI=\"0.mp4\""]
        for (segment, duration) in durations.enumerated() {
            lines.append(String(format: "#EXTINF:%.6f,", duration))
            lines.append("0-\(segment).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// A track's media playlist: fragmented MP4 after its initialization segment, or WebVTT for subtitles.
    func mediaPlaylist(track index: Int) -> String {
        let durations = (0..<segments).map { Double(bounds[$0 + 1] - bounds[$0]) / 1_000_000 }
        let target = Int((durations.max() ?? 1).rounded(.up))
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(max(1, target))", "#EXT-X-MEDIA-SEQUENCE:0",
                     "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-INDEPENDENT-SEGMENTS"]
        let text = tracks[index].kind == .subtitle
        if !text { lines.append("#EXT-X-MAP:URI=\"\(index).mp4\"") }
        for (segment, duration) in durations.enumerated() {
            lines.append(String(format: "#EXTINF:%.6f,", duration))
            lines.append("\(index)-\(segment).\(text ? "vtt" : "m4s")")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// A Dolby Vision 5 picture, served as it is: it has no HDR10 picture to convert to SDR.
    var isDolbyVision: Bool { tracks[0].kind == .video && tracks[0].mode == .copy && tracks[0].dolbyVision == .dvh1 }

    var videoRange: String {
        let stream = tracks[0].stream
        if tracks[0].toneMap { return "SDR" }
        if tracks[0].mode == .copy, tracks[0].dolbyVision == .dvh1 { return "PQ" }
        return stream.colorTransfer == 16 ? "PQ" : stream.colorTransfer == 18 ? "HLG" : "SDR"
    }

    private func bandwidth(peak: Bool) -> Int {
        let seconds = Double(bounds[bounds.count - 1] - bounds[0]) / 1_000_000
        let audio = tracks.filter { $0.kind == .audio }.map { $0.mode == .copy ? Int($0.stream.bitRate) : $0.bitRate }.max() ?? 0
        let video = tracks[0]
        var bits: Double
        if video.mode != .copy { bits = Double(video.bitRate + audio) }
        else if size > 0, seconds > 0 { bits = Double(size) * 8 / seconds }
        else { bits = Double(max(Int(video.stream.bitRate), 8_000_000) + audio) }
        return Int(bits * (peak ? 1.5 : 1))
    }

    private func quoted(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ") }

    /// The HLS CHANNELS attribute: Apple's authoring spec names Dolby Atmos in E-AC-3 "16/JOC".
    static func channels(_ track: Track) -> String {
        guard track.mode == .copy else { return "\(track.channels)" }
        return track.stream.isAtmos ? "16/JOC" : "\(track.stream.channels)"
    }

    /// The stream's title, or its language, or its format.
    static func displayName(_ track: Track) -> String {
        let stream = track.stream
        let title = stream.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        if let tag = languageTag(stream.language), let name = L10n.locale.localizedString(forLanguageCode: tag) { return name }
        return format(track) ?? stream.codec.uppercased()
    }

    /// The stream's format as the player's menus name it: "TrueHD 5.1", "E-AC-3 5.1 Atmos", "PGS". Nil for a subtitle
    /// file or translation, which isn't a stream of the file.
    static func format(_ track: Track) -> String? {
        let stream = track.stream
        guard stream.index >= 0 else { return nil }
        var format = codecName(stream.codec)
        // FFmpeg's DTS-HD profiles: High Resolution, Master Audio (and its DTS:X kinds).
        if stream.codec == "dts" { format = [50: "DTS-HD HRA", 60: "DTS-HD MA", 61: "DTS:X", 62: "DTS:X"][stream.profile] ?? format }
        guard stream.kind == .audio else { return format }
        return "\(format) \(layout(stream.channels))" + (stream.isAtmos && track.mode == .copy ? " Atmos" : "")
    }

    /// An FFmpeg codec name as the menus show it: "E-AC-3", "PGS".
    static func codecName(_ codec: String) -> String {
        let names = ["ac3": "AC-3", "eac3": "E-AC-3", "dts": "DTS", "truehd": "TrueHD", "pcm_bluray": "LPCM", "pcm_dvd": "LPCM",
                     "subrip": "SRT", "ass": "ASS", "ssa": "SSA", "webvtt": "WebVTT", "mov_text": "Text",
                     "hdmv_pgs_subtitle": "PGS", "dvd_subtitle": "VobSub"]
        return names[codec] ?? codec.uppercased()
    }

    /// A channel count as the menus show it: "5.1".
    static func layout(_ channels: Int) -> String { [1: "1.0", 2: "2.0", 6: "5.1", 8: "7.1"][channels] ?? "\(channels)ch" }

    /// What the player's menus add to each audio and subtitle track's language, by its NAME in the master playlist
    /// (its option's title): its own title and its format.
    func trackDetails() -> (audio: [String: TrackDetail], subtitles: [String: TrackDetail]) {
        func details(_ kind: Stream.Kind) -> [String: TrackDetail] {
            var result: [String: TrackDetail] = [:]
            for (index, name) in names(of: kind) {
                let track = tracks[index]
                result[name] = TrackDetail(title: track.stream.title.trimmingCharacters(in: .whitespacesAndNewlines), format: Self.format(track))
            }
            return result
        }
        return (details(.audio), details(.subtitle))
    }

    /// The BCP 47 tag HLS wants for a Matroska (ISO 639-2) language code; nil when it names none.
    static func languageTag(_ code: String) -> String? {
        let code = code.lowercased().trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty, !["und", "mis", "mul", "zxx"].contains(code), code.allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
        let tags = ["chi": "zh", "zho": "zh", "cmn": "zh", "eng": "en", "jpn": "ja", "kor": "ko", "fre": "fr", "fra": "fr",
                    "ger": "de", "deu": "de", "spa": "es", "rus": "ru", "ita": "it", "por": "pt", "tha": "th", "vie": "vi",
                    "ara": "ar", "hin": "hi", "ind": "id", "may": "ms", "msa": "ms", "dut": "nl", "nld": "nl", "pol": "pl",
                    "tur": "tr", "swe": "sv", "cze": "cs", "ces": "cs", "gre": "el", "ell": "el", "heb": "he", "hun": "hu",
                    "dan": "da", "fin": "fi", "nor": "no", "nob": "nb", "ukr": "uk", "rum": "ro", "ron": "ro", "fil": "fil", "tgl": "tl",
                    "chs": "zh-Hans", "cht": "zh-Hant"]
        return tags[code] ?? code
    }

    // MARK: - Codec strings

    /// The track's CODECS entry, from its initialization segment (the decoder configuration the writer made).
    func codec(track index: Int, initialization data: Data) -> String? {
        let track = tracks[index]
        switch track.kind {
        case .audio:
            if track.mode == .aac { return "mp4a.40.2" }
            if track.mode == .flac { return "fLaC" }
            switch track.stream.codec {
            case "aac": return track.stream.profile == 4 ? "mp4a.40.5" : track.stream.profile == 28 ? "mp4a.40.29" : "mp4a.40.2"
            case "ac3": return "ac-3"
            case "eac3": return "ec-3"
            case "flac": return "fLaC"
            case "alac": return "alac"
            default: return nil
            }
        case .video:
            let codec = track.mode == .h264 ? "h264" : track.mode == .hevc ? "hevc" : track.stream.codec
            switch codec {
            case "h264": return Self.box("avcC", in: data).flatMap(Self.avcCodec)
            case "hevc":
                if track.mode == .copy, track.dolbyVision == .dvh1, let dovi = Self.box("dvcC", in: data) ?? Self.box("dvvC", in: data) {
                    return Self.doviCodec(dovi)?.codec
                }
                return Self.box("hvcC", in: data).flatMap { Self.hevcCodec($0) }
            case "av1": return Self.box("av1C", in: data).flatMap(Self.av1Codec)
            default: return nil
            }
        default: return nil
        }
    }

    /// A profile 8 picture's Dolby Vision entry for SUPPLEMENTAL-CODECS (profile 7's too, made 8.1).
    func supplementalCodec(initialization data: Data) -> String? {
        guard tracks[0].mode == .copy, [.hvc1, .profile81].contains(tracks[0].dolbyVision),
              let dovi = Self.box("dvcC", in: data) ?? Self.box("dvvC", in: data), let value = Self.doviCodec(dovi) else { return nil }
        guard let brand = [1: "db1p", 2: "db2g", 4: "db4h"][value.compatibility] else { return nil }
        return "\(value.codec)/\(brand)"
    }

    /// The payload of the first box of this type in an initialization segment (a box header right before it).
    static func box(_ type: String, in data: Data) -> Data? {
        let bytes = [UInt8](data), tag = [UInt8](type.utf8)
        guard bytes.count >= 8 else { return nil }
        var at = 4
        while at + 4 <= bytes.count {
            if bytes[at..<at + 4].elementsEqual(tag) {
                let size = bytes[at - 4..<at].reduce(0) { $0 << 8 | Int($1) }
                if size >= 8, at - 4 + size <= bytes.count { return Data(bytes[at + 4..<at - 4 + size]) }
            }
            at += 1
        }
        return nil
    }

    static func avcCodec(_ config: Data) -> String? {
        let bytes = [UInt8](config)
        guard bytes.count >= 4, bytes[0] == 1 else { return nil }
        return String(format: "avc1.%02x%02x%02x", bytes[1], bytes[2], bytes[3])
    }

    /// RFC 6381 for HEVC: profile space and profile, compatibility flags in reverse bit order, tier and level,
    /// then the constraint bytes without trailing zeros.
    static func hevcCodec(_ config: Data, tag: String = "hvc1") -> String? {
        let bytes = [UInt8](config)
        guard bytes.count >= 13 else { return nil }
        let space = ["", "A", "B", "C"][Int(bytes[1] >> 6)]
        let tier = bytes[1] & 0x20 != 0 ? "H" : "L"
        let profile = bytes[1] & 0x1f
        let flags = bytes[2..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var reversed: UInt32 = 0
        for bit in 0..<32 where flags & (1 << bit) != 0 { reversed |= 1 << (31 - bit) }
        var constraints = Array(bytes[6..<12])
        while constraints.last == 0 { constraints.removeLast() }
        var parts = [tag, "\(space)\(profile)", String(reversed, radix: 16, uppercase: true), "\(tier)\(bytes[12])"]
        parts += constraints.map { String($0, radix: 16, uppercase: true) }
        return parts.joined(separator: ".")
    }

    static func doviCodec(_ config: Data) -> (codec: String, compatibility: Int)? {
        let bytes = [UInt8](config)
        guard bytes.count >= 5 else { return nil }
        let profile = Int(bytes[2] >> 1), level = Int(bytes[2] & 1) << 5 | Int(bytes[3] >> 3)
        return (String(format: "dvh1.%02d.%02d", profile, level), Int(bytes[4] >> 4))
    }

    static func av1Codec(_ config: Data) -> String? {
        let bytes = [UInt8](config)
        guard bytes.count >= 3, bytes[0] & 0x80 != 0 else { return nil }
        let profile = bytes[1] >> 5, level = bytes[1] & 0x1f
        let tier = bytes[2] & 0x80 != 0 ? "H" : "M"
        let depth = bytes[2] & 0x20 != 0 ? 12 : bytes[2] & 0x40 != 0 ? 10 : 8
        return String(format: "av01.%d.%02d%@.%02d", profile, level, tier, depth)
    }

    // MARK: - Subtitles

    struct Cue: Sendable, Equatable {
        var start: Int64, end: Int64
        var text: String
    }

    /// A subtitle packet's text as WebVTT cue text: SubRip keeps its italics and bold, ASS loses its styling
    /// (WebVTT has none of its own to map it to). Nil for an empty event or an ASS drawing.
    static func cueText(_ data: Data, codec: String) -> String? {
        var text: String
        switch codec {
        case "ass", "ssa":
            // FFmpeg's ASS events: ReadOrder, Layer, Style, Name, MarginL, MarginR, MarginV, Effect, Text.
            let fields = String(decoding: data, as: UTF8.self).split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return nil }
            text = String(fields[8])
            if text.firstMatch(of: /\{[^}]*\\p[1-9]/) != nil { return nil }
            text = text.replacing(/\{[^}]*\}/, with: "")
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
            text = escaped(text)
        case "mov_text":
            let bytes = [UInt8](data)
            guard bytes.count >= 2 else { return nil }
            let length = min(Int(bytes[0]) << 8 | Int(bytes[1]), bytes.count - 2)
            text = escaped(String(decoding: bytes[2..<2 + length], as: UTF8.self))
        case "webvtt":
            text = String(decoding: data, as: UTF8.self)
        default:
            // SubRip and plain text: keep <i>, <b> and <u>, drop the rest (<font>, ASS-style {\an8}).
            text = String(decoding: data, as: UTF8.self).replacing(/\{\\[^}]*\}/, with: "")
            let kept = /<(\/?)([ibu])>/.ignoresCase()
            text = text.replacing(kept) { "\u{1}\($0.output.1)\($0.output.2.lowercased())\u{2}" }
            text = escaped(text.replacing(/<[^>]*>/, with: ""))
                .replacingOccurrences(of: "\u{1}", with: "<").replacingOccurrences(of: "\u{2}", with: ">")
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacing(/\n{2,}/, with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // "-->" would end the cue's timing line early.
        text = text.replacingOccurrences(of: "-->", with: "->")
        return text.isEmpty ? nil : text
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// A subtitle segment. Cue times are the file's; X-TIMESTAMP-MAP places them on the media's timeline,
    /// which runs `offset` ahead.
    static func webVTT(_ cues: [Cue], offset: Int64) -> String {
        var text = "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:\(offset * 9 / 100),LOCAL:00:00:00.000\n"
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            text += "\n\(time(cue.start)) --> \(time(max(cue.end, cue.start + 1_000)))\n\(cue.text)\n"
        }
        return text
    }

    static func time(_ microseconds: Int64) -> String {
        let milliseconds = max(0, microseconds) / 1_000
        return String(format: "%02lld:%02lld:%02lld.%03lld", milliseconds / 3_600_000, milliseconds / 60_000 % 60, milliseconds / 1_000 % 60, milliseconds % 1_000)
    }
}
