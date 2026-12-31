import Foundation

/// The Apple TV player's clock (#7942, #10915): off, with the transport bar as it always has, or kept on the
/// picture while the controls are hidden. With the controls unless chosen otherwise, so the picture stays bare
/// by default; Always Show Clock from before the choice existed still means always.
public enum TVPlayerClock {
    public static let alwaysKey = "player.tvClockAlways"
    public static func shows(always: Bool, controls: Bool) -> Bool { always || controls }

    /// When the clock is on the picture (#10915): never, while the controls show, or always.
    public enum Mode: String, CaseIterable, Sendable {
        case off
        case withControls
        case always
        public static let key = "player.tvClockMode"
        /// A stored choice wins; without one, Always Show Clock as it was left decides.
        public init(stored: String?, always: Bool) {
            self = stored.flatMap(Self.init(rawValue:)) ?? (always ? .always : .withControls)
        }
        public var next: Mode {
            let all = Self.allCases
            return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
        }
        public func shows(controls: Bool) -> Bool {
            switch self {
            case .off: false
            case .withControls: controls
            case .always: true
            }
        }
        public func title(language: String? = nil) -> String {
            switch self {
            case .off: L10n.text("Off", language: language)
            case .withControls: L10n.text("With Controls", language: language)
            case .always: L10n.text("Always Show", language: language)
            }
        }
    }

    /// Which top corner the clock sits in (#7942): the right, as it always has, or the left. The bottom corners
    /// hold the title logo and the video tags over the transport bar, so the clock stays at the top.
    public enum Corner: String, CaseIterable, Sendable {
        case topRight
        case topLeft
        public static let key = "player.tvClockCorner"
        public init(stored: String?) { self = stored.flatMap(Self.init(rawValue:)) ?? .topRight }
        public var next: Corner { self == .topRight ? .topLeft : .topRight }
        public func title(language: String? = nil) -> String {
            switch self {
            case .topRight: L10n.text("Top Right", language: language)
            case .topLeft: L10n.text("Top Left", language: language)
            }
        }
    }
}

/// The title's artwork (its logo) at the bottom left of the picture (#11037): with the controls as it always
/// has, or kept there while they are hidden when Always Show Title Artwork is on. Off unless chosen, so the
/// picture stays bare by default.
public enum TitleArtwork {
    public static let alwaysKey = "player.titleArtworkAlways"

    /// Whether the artwork is kept on the bare picture: only when chosen, and only while the controls are
    /// hidden, since their row over the seek bar carries it while they show, so there are never two.
    public static func showsOnBarePicture(always: Bool, controls: Bool) -> Bool { always && !controls }
}

/// The clock shown by itself on the hour (#7925): the corner readout (or the TV's clock) comes up for the first minute of each
/// hour and then goes again, for viewers who don't want it kept on the picture. A whole minute, so the clock still redraws only
/// as the minute turns. Off unless chosen; Always Show still keeps it there the whole time.
public enum PlayerHourlyClock {
    public static let key = "player.timeOnHour"
    public static func shows(enabled: Bool, at date: Date, calendar: Calendar = .current) -> Bool {
        enabled && calendar.component(.minute, from: date) == 0
    }
}

/// What the playing variant needs, from AVFoundation's once-a-second bitrate samples (#10912). Its average counts a
/// half-fetched segment's bytes against finished durations, so it runs high mid-segment and settles at each boundary:
/// the lowest of the recent samples is the settled one. The lowest ever seen is not: one early sample of a stream
/// still opening (14 KB/s in the report) then stayed for the whole play, and the slow-connection line, which compares
/// what arrives against this, could never appear. A sample only holds for `window` seconds, so that one lets go.
public struct RequiredRate: Sendable, Equatable {
    /// Samples kept: at one a second, how long a low sample can hold the answer down.
    static let window = 10
    private var samples: [Double] = []

    public init() {}

    /// The next sample in bytes a second (nil when the log says nothing this second: the recent samples stand), and
    /// what the video needs now. A sample that is not a positive finite rate is no sample.
    public mutating func update(_ current: Double?) -> Double? {
        if let current, current > 0, current.isFinite {
            samples.append(current)
            if samples.count > Self.window { samples.removeFirst(samples.count - Self.window) }
        }
        return samples.min()
    }

    /// Forgets the samples (a new item).
    public mutating func reset() { samples = [] }
}

/// Whether a host is worth naming on the wait screen (#10912). A stream's segment host can be a bare identifier —
/// 32 hex digits in the report — which tells the viewer nothing and reads as a fault; the wait says "the video
/// server" for those, as it already did for this device's own proxies. A name with a dot in it, an address, and a
/// short local name are a server the viewer can recognise, so they stand.
public enum PlaybackServer {
    public static func isDisplayable(_ host: String?) -> Bool {
        guard let host, !host.isEmpty, !["127.0.0.1", "localhost"].contains(host) else { return false }
        let bareIdentifier = !host.contains(".") && host.count >= 16 && host.allSatisfy { $0.isHexDigit }
        return !bareIdentifier
    }
}

/// What the player's info panel shows (Settings → Show Video Info, off by default): the picture, the sound and the
/// stream's rate, one line each, from what AVFoundation reports about the playing item; and the short tags over the
/// seek bar (`badges`), which show with the controls. Only the wording lives here; the app reads the values.
public struct PlaybackInfo: Equatable, Sendable {
    public static let key = "showsPlaybackInfo"

    /// The picture's display size in pixels.
    public var width = 0
    public var height = 0
    public var frameRate: Double?
    /// The video format's four-character code ('hvc1', 'avc1', …).
    public var videoCodec: UInt32?
    /// The video's transfer function (kCMFormatDescriptionExtension_TransferFunction), which tells HDR apart.
    public var transferFunction: String?
    public var audioCodec: UInt32?
    public var sampleRate: Double?
    public var channels: Int?
    /// What the stream plays at, in bits per second.
    public var bitrate: Double?
    /// What arrives over the network, in bytes per second.
    public var download: Double?
    /// The video plays from a file on this device (a download, a local file): its bytes are read from disk,
    /// not downloaded, so the network line says Local instead of a download speed (#10704).
    public var local = false
    /// The Dolby Vision profile the playing picture carries (its dvcC/dvvC box: 5, 8, …), else nil.
    public var dolbyVisionProfile: Int?
    /// The source's Dolby Vision profile when the repackager served its picture without it or as another profile:
    /// profile 7's two layers, which Apple devices don't decode, play as profile 8.1 (the base layer and Dolby's
    /// metadata), or as their HDR10 base when the picture is converted.
    public var droppedDolbyVisionProfile: Int?
    /// Dolby Vision 7's enhancement layer, "FEL" (full: a residual the base layer lacks) or "MEL" (minimal), as the
    /// source's first RPU says; nil for other profiles or when unknown.
    public var dolbyVisionLayer: String?
    /// Both of Dolby Vision 7's layers are composed into the picture (AetherEngine's dual-layer route), not just its
    /// base layer played (`droppedDolbyVisionProfile`).
    public var dolbyVisionComposed = false
    /// Whether this device decodes the video's format in hardware; nil when unknown.
    public var hardwareDecoding: Bool?
    /// The rate frames reach the screen when Smooth Motion adds in-between frames (60), else nil.
    public var smoothedFrameRate: Double?
    /// The upscaler drawing the frames on screen (#3646): "SR" (Apple's super resolution), "Anime4K", "Waifu2x".
    /// Nil unless it really upscales now: switched on, it steps aside for a picture as big as the screen, HDR or heat.
    public var upscaler: String?
    /// SDR to HDR turns the frames on screen into HDR ones.
    public var convertedToHDR = false
    /// The size in bytes of the file the video plays from (#3636), where the app knows it: a file here, a drive's
    /// file, a web server's single file. A stream (HLS) has none.
    public var fileSize: Int64?
    /// What plays when it isn't the file: a drive's transcoded copy (`CloudStreams.DriveCopy.summary`).
    public var driveCopy: String?

    public init() {}

    public var isEmpty: Bool { video == nil && audio == nil && network() == nil && file() == nil && driveCopy == nil }

    /// "HEVC · 3840×2160 · 23.98 fps · HDR10"
    public var video: String? {
        var parts: [String] = []
        var codec = videoCodec.map(Self.videoName)
        // Profile 8 rides on an hvc1 entry: its HDR10 base layer plus Dolby Vision's box. Profile 7 says what became
        // of its two layers: "Dolby Vision 7 FEL (HEVC)" composed, "Dolby Vision 7 FEL→8.1 (HEVC)", "…→HDR10 (HEVC)".
        if let vision = dolbyVision, let name = codec {
            let base = name.hasPrefix("Dolby Vision (") ? String(name.dropFirst("Dolby Vision (".count).dropLast()) : name
            codec = "Dolby Vision \(vision.long) (\(base))"
        }
        if let codec { parts.append(codec) }
        if width > 0, height > 0 { parts.append("\(width)×\(height)") }
        if let frameRate, frameRate.isFinite, frameRate > 0 {
            // Smooth Motion's rate beside the file's own, as the tag over the seek bar writes it (#8563):
            // the panel alone read as if nothing had changed.
            if let smoothedFrameRate, smoothedFrameRate.isFinite,
               Self.roundedRate(smoothedFrameRate) > Self.roundedRate(frameRate) {
                parts.append(Self.number(frameRate, digits: 2) + "→" + Self.number(smoothedFrameRate, digits: 2) + " fps")
            } else {
                parts.append(Self.number(frameRate, digits: 2) + " fps")
            }
        }
        // Dolby Vision names itself; its base layer's transfer function would only repeat it.
        if codec?.hasPrefix("Dolby Vision") != true, let range = transferFunction.flatMap(Self.dynamicRange) { parts.append(range) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "AAC · 48 kHz · 2.0"
    public var audio: String? {
        var parts: [String] = []
        if let audioCodec { parts.append(Self.audioName(audioCodec)) }
        if let sampleRate, sampleRate.isFinite, sampleRate > 0 { parts.append(Self.number(sampleRate / 1000, digits: 1) + " kHz") }
        if let channels, channels > 0 { parts.append(Self.layout(channels)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Bitrate 4.2 Mb/s · Download 1.3 MB/s"
    public func network(language: String? = nil) -> String? {
        var parts: [String] = []
        if let bitrate, bitrate.isFinite, bitrate > 0 { parts.append(L10n.text("Bitrate %@", Self.bits(bitrate), language: language)) }
        if local {
            parts.append(L10n.text("Local", language: language))
        } else if let download, download.isFinite, download >= 0, bitrate != nil || download > 0 {
            parts.append(L10n.text("Download %@", Self.bytes(download), language: language))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "File Size 12.3 GB"
    public func file(language: String? = nil) -> String? {
        guard let fileSize, fileSize > 0 else { return nil }
        return L10n.text("File Size %@", Self.fileBytes(fileSize, spaced: true), language: language)
    }

    /// The tags over the seek bar, in MiraPlay's order: how the video is decoded, its range, its format, its size,
    /// its frame rate, its bitrate and its file's size. ["HW", "DV P8", "H265", "4K", "24FPS", "25Mbps", "12.3GB"];
    /// with Smooth Motion "24→60FPS" (#519); profile 7 played as 8.1 "DV P7→P8.1", as its HDR10 base "DV P7→HDR10".
    /// Upscaled, the upscaler follows the size ("720P", "Anime4K"), and SDR made HDR is "SDR→HDR" (#3646).
    public var badges: [String] { tags.map(\.text) }

    /// One of the tags over the seek bar, with what it tells, which a tag style may hide or color (#3935).
    public struct Tag: Hashable, Sendable {
        public var kind: PlaybackTagStyle.Kind
        public var text: String
        public init(_ kind: PlaybackTagStyle.Kind, _ text: String) { self.kind = kind; self.text = text }
    }

    /// `badges` with what each tells.
    public var tags: [Tag] {
        var tags: [Tag] = []
        if let hardwareDecoding, videoCodec != nil { tags.append(Tag(.decoding, hardwareDecoding ? "HW" : "SW")) }
        let code = videoCodec.map(Self.fourCC)
        if let vision = dolbyVision { tags.append(Tag(.range, vision.short)) }
        else if let code, Self.dolbyVision.contains(code) { tags.append(Tag(.range, "DV")) }
        else if let range = transferFunction.flatMap(Self.dynamicRange) { tags.append(Tag(.range, range)) }
        else if convertedToHDR { tags.append(Tag(.range, "SDR→HDR")) }
        if let code, let short = Self.shortVideoName(code) { tags.append(Tag(.codec, short)) }
        if let size = Self.sizeName(width: width, height: height) { tags.append(Tag(.resolution, size)) }
        if let upscaler, !upscaler.isEmpty { tags.append(Tag(.resolution, upscaler)) }
        if let frameRate, frameRate.isFinite, frameRate > 0 {
            let source = Self.roundedRate(frameRate)
            if let smoothedFrameRate, smoothedFrameRate.isFinite, Self.roundedRate(smoothedFrameRate) > source {
                tags.append(Tag(.frameRate, "\(source)→\(Self.roundedRate(smoothedFrameRate))FPS"))
            } else {
                tags.append(Tag(.frameRate, "\(source)FPS"))
            }
        }
        if let bitrate, bitrate.isFinite, bitrate > 0 { tags.append(Tag(.bitrate, Self.shortBits(bitrate))) }
        // How big the file is (#3636): of two copies of a 4K film, the bigger one is usually the sharper.
        if let fileSize, fileSize > 0 { tags.append(Tag(.fileSize, Self.fileBytes(fileSize, spaced: false))) }
        return tags
    }

    /// What the tags (`short`) and the panel (`long`, after "Dolby Vision ") say of the picture's Dolby Vision: the
    /// profile it plays as, and for profile 7 its enhancement layer and what became of it. Both layers composed:
    /// "DV P7 FEL"; made 8.1 (the base layer and the converted RPU): "DV P7 FEL→P8.1"; the base layer alone:
    /// "DV P7 FEL→HDR10", or "DV P7 FEL→SDR" converted. Nil without Dolby Vision, or with a Dolby Vision entry that names no profile ("DV").
    var dolbyVision: (short: String, long: String)? {
        let layer = dolbyVisionLayer.map { " " + $0 } ?? ""
        if dolbyVisionComposed, let source = droppedDolbyVisionProfile ?? dolbyVisionProfile {
            return ("DV P\(source)\(layer)", "\(source)\(layer)")
        }
        if let dolbyVisionProfile, let source = droppedDolbyVisionProfile, source != dolbyVisionProfile {
            return ("DV P\(source)\(layer)→P\(dolbyVisionProfile).1", "\(source)\(layer)→\(dolbyVisionProfile).1")
        }
        if let dolbyVisionProfile { return ("DV P\(dolbyVisionProfile)\(layer)", "\(dolbyVisionProfile)\(layer)") }
        if let source = droppedDolbyVisionProfile, let range = transferFunction.flatMap(Self.dynamicRange) {
            return ("DV P\(source)\(layer)→" + range, "\(source)\(layer)→" + range)
        }
        // Its base layer converted to SDR (a screen without HDR: AVPlayer's H.264 copy, AetherEngine's software decoder).
        if let source = droppedDolbyVisionProfile, videoCodec != nil { return ("DV P\(source)\(layer)→SDR", "\(source)\(layer)→SDR") }
        return nil
    }

    /// 850 MB, 12.3 GB, 105 GB (decimal units, as the Files app counts); "850MB" in a tag.
    static func fileBytes(_ bytes: Int64, spaced: Bool) -> String {
        let value = Double(bytes)
        let (amount, unit) = value >= 1e9 ? (value / 1e9, "GB") : value >= 1e6 ? (value / 1e6, "MB") : (value / 1e3, "KB")
        return number(amount, digits: unit == "GB" && amount < 100 ? 1 : 0) + (spaced ? " " : "") + unit
    }

    /// 850Kbps, 2.5Mbps, 25Mbps.
    static func shortBits(_ perSecond: Double) -> String {
        if perSecond < 1_000_000 { return "\(Int((perSecond / 1000).rounded()))Kbps" }
        return number(perSecond / 1_000_000, digits: perSecond < 10_000_000 ? 1 : 0) + "Mbps"
    }

    /// The profile in a Dolby Vision configuration box's payload (dvcC, dvvC, dvwC): 7 bits after the version.
    public static func dolbyVisionProfile(config: Data) -> Int? {
        let bytes = [UInt8](config)
        guard bytes.count >= 4 else { return nil }
        return Int(bytes[2] >> 1)
    }

    static let dolbyVision: Set<String> = ["dvh1", "dvhe", "dva1", "dvav", "dav1"]

    /// The codec as players' tags write it: H264, H265, AV1. Dolby Vision is its base layer's codec, with a DV tag.
    static func shortVideoName(_ code: String) -> String? {
        switch code {
        case "avc1", "avc3", "dva1", "dvav": "H264"
        case "hvc1", "hev1", "dvh1", "dvhe": "H265"
        case "av01", "dav1": "AV1"
        case "vp08": "VP8"
        case "vp09": "VP9"
        case "mp4v": "MPEG4"
        case "mp2v", "mpg2": "MPEG2"
        case "apcn", "apch", "apcs", "apco", "ap4h", "ap4x": "ProRes"
        default: code.hasPrefix("0x") ? nil : code.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    /// 4K, 2K, 1080P, 720P, else the height: by the longer side too, so a 3840×1600 film is 4K, not "1600P".
    static func sizeName(width: Int, height: Int) -> String? {
        guard width > 0, height > 0 else { return nil }
        let long = max(width, height), short = min(width, height)
        if long >= 3200 || short >= 2000 { return "4K" }
        if long >= 2300 || short >= 1300 { return "2K" }
        if long >= 1700 || short >= 1000 { return "1080P" }
        if long >= 1100 || short >= 700 { return "720P" }
        return "\(short)P"
    }

    /// 23.976 → 24, 29.97 → 30, 59.94 → 60.
    static func roundedRate(_ rate: Double) -> Int { Int(rate.rounded()) }

    /// The frame rates videos are made at.
    static let standardRates: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 119.88, 120]

    /// A measured frame rate held steady for one item (#6130). AVPlayer's measured rate (read when a stream declares
    /// none) wanders around the real one and reads 0 now and then, so the tag went 60FPS, 59FPS, gone and back each
    /// second, and a badge pack, which has a picture for 60FPS only, made the badge blink. A reading within 3% of a
    /// standard rate settles on that rate for the rest of the item; until one does, the reading stands, and a 0 keeps
    /// the last one. `held` is what this returned for the item's previous reading.
    public static func steadyFrameRate(measured: Double, held: Double?) -> Double? {
        if let held, standardRates.contains(held) { return held }
        guard measured.isFinite, measured > 0 else { return held }
        if let standard = standardRates.min(by: { abs($0 - measured) < abs($1 - measured) }),
           abs(standard - measured) <= standard * 0.03 {
            return standard
        }
        return measured
    }

    // MARK: Names

    public static func videoName(_ code: UInt32) -> String {
        switch fourCC(code) {
        case "avc1", "avc3": "H.264"
        case "hvc1", "hev1": "HEVC"
        case "dvh1", "dvhe": "Dolby Vision (HEVC)"
        case "dva1", "dvav": "Dolby Vision (H.264)"
        case "dav1": "Dolby Vision (AV1)"
        case "av01": "AV1"
        case "vp08": "VP8"
        case "vp09": "VP9"
        case "mp4v": "MPEG-4"
        case "mp2v", "mpg2": "MPEG-2"
        case "jpeg", "mjpa", "mjpb": "Motion JPEG"
        case "apcn", "apch", "apcs", "apco", "ap4h", "ap4x": "ProRes"
        case let other: other.hasPrefix("0x") ? other : other.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    public static func audioName(_ code: UInt32) -> String {
        switch fourCC(code) {
        case "aac ", "mp4a": "AAC"
        case "aach": "HE-AAC"
        case "aacp": "HE-AAC v2"
        case "aacl": "AAC-LD"
        case "aace": "AAC-ELD"
        case "ac-3": "Dolby Digital"
        case "ec-3": "Dolby Digital Plus"
        case "ac-4": "Dolby AC-4"
        case ".mp3": "MP3"
        case ".mp2": "MP2"
        case "alac": "ALAC"
        case "flac", "fLaC": "FLAC"
        case "opus": "Opus"
        case "lpcm": "PCM"
        case let other: other.hasPrefix("0x") ? other : other.trimmingCharacters(in: CharacterSet(charactersIn: " .")).uppercased()
        }
    }

    /// HDR10 for PQ, HLG; nothing for standard range.
    public static func dynamicRange(_ transferFunction: String) -> String? {
        switch transferFunction {
        case "SMPTE_ST_2084_PQ": "HDR10"
        case "ITU_R_2100_HLG": "HLG"
        default: nil
        }
    }

    static func layout(_ channels: Int) -> String {
        switch channels {
        case 1: "1.0"
        case 2: "2.0"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(channels) ch"
        }
    }

    /// 850 kb/s, 4.2 Mb/s, 120 Mb/s.
    static func bits(_ perSecond: Double) -> String {
        perSecond < 1_000_000 ? "\(Int((perSecond / 1000).rounded())) kb/s" : number(perSecond / 1_000_000, digits: perSecond < 100_000_000 ? 1 : 0) + " Mb/s"
    }

    /// 0 KB/s, 640 KB/s, 1.3 MB/s.
    static func bytes(_ perSecond: Double) -> String {
        perSecond < 1_000_000 ? "\(Int((perSecond / 1000).rounded())) KB/s" : number(perSecond / 1_000_000, digits: perSecond < 100_000_000 ? 1 : 0) + " MB/s"
    }

    /// At most `digits` decimals, trailing zeros dropped: 25, 23.98, 29.97, 44.1.
    static func number(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    static func fourCC(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (32..<127).contains($0) }) else { return String(format: "0x%08X", code) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Settings › Playback › Show Network Speed (#2261, #6831): what arrives and what the video plays at, on one small line in
/// a corner of the player, apart from the full Video Info. Off unless turned on.
public enum NetworkSpeedReadout {
    public static let key = "player.networkSpeed"
    /// Always Show, under Show Network Speed (#7642): on, the line stays on the picture as it always has;
    /// off, it comes and goes with the controls, as the time, battery and Video Info do. On unless
    /// turned off, so turning the line on keeps meaning what it meant before the choice existed.
    public static let alwaysKey = "player.networkSpeedAlways"
    public static let alwaysStandard = true

    /// Whether the line is on the picture: shown, and either kept there or the controls are up.
    public static func shows(shown: Bool, always: Bool, controls: Bool) -> Bool {
        shown && (always || controls)
    }

    /// "Bitrate 4.2 Mb/s · Download 1.3 MB/s", from what the player measures: nil until there is something to show.
    public static func text(bitrate: Double?, download: Double?, local: Bool = false, language: String? = nil) -> String? {
        var info = PlaybackInfo()
        info.bitrate = bitrate
        info.download = download
        info.local = local
        return info.network(language: language)
    }
}

/// Settings › Playback › Hide Video Info After (#3035): each time the Video Info panel shows, it goes again after this
/// many seconds, while its switch stays on. 0 (Never) keeps it up as long as it shows.
public enum PlaybackInfoHide {
    public static let key = "player.infoHideAfter"
    public static let choices: [Double] = [5, 10, 30, 60]
}
