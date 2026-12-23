import Foundation

/// What a file's name says about its picture and sound, for the media badges people know from Emby, Jellyfin and Infuse
/// (4K, Dolby Vision, Atmos; #2542, #2111, #1258). Those servers read the file itself; a source's episodes are only names,
/// and drive files carry the release's tags in them: "Thunderbolts.2025.2160p.WEB-DL.DV.HDR10.H.265.DDP5.1.Atmos.mkv",
/// "S01E25.2160p.60fps.WEB-DL.HDR.Vivid.H.265.AAC.mkv", 【4K 杜比视界 60帧】. Display only, read from the name: nothing is
/// probed, and a name that says nothing gives no badges.
public struct MediaTags: Hashable, Sendable {
    /// The picture's size, by its line count or its name: 2160p and UHD are 4K.
    public enum Resolution: Int, MediaTagRank, Sendable { case sd = 1, hd, fullHD, qhd, uhd, uhd8K }
    /// The best of what a name lists: "DV.HDR10" is Dolby Vision, which plays as HDR10 where it can't.
    public enum DynamicRange: Int, MediaTagRank, Sendable { case hdr = 1, hlg, hdr10, hdrVivid, hdr10Plus, dolbyVision }
    /// The sound worth a badge: a stereo AAC track isn't. Atmos rides on TrueHD or DD+, and wins over either.
    public enum Audio: Int, MediaTagRank, Sendable { case dts = 1, ddPlus, audioVivid, trueHD, dtsHD, dtsX, atmos }
    public enum Codec: Int, MediaTagRank, Sendable { case h264 = 1, vp9, h265, av1 }
    /// Straight from the disc: a remux of it, or the disc's own folder or image (原盘, BDMV, .iso).
    public enum Source: Int, MediaTagRank, Sendable { case disc = 1, remux }

    public var resolution: Resolution?
    public var dynamicRange: DynamicRange?
    public var audio: Audio?
    public var codec: Codec?
    public var source: Source?
    /// 50, 60 or 120: only a rate past the usual 24 to 30 is worth a badge.
    public var frameRate: Int?

    public init() {}

    public init(_ name: String) {
        // Most names (第1集, 正片) hold no Latin letter and none of the Chinese words: no need to look further.
        guard name.utf8.contains(where: { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A }) || Self.chineseWords.contains(where: name.contains)
        else { return }
        let range = NSRange(name.startIndex..., in: name)
        resolution = Self.best(Self.resolutions, in: name, range).flatMap(Resolution.init(rawValue:))
        dynamicRange = Self.best(Self.ranges, in: name, range).flatMap(DynamicRange.init(rawValue:))
        audio = Self.best(Self.audios, in: name, range).flatMap(Audio.init(rawValue:))
        codec = Self.best(Self.codecs, in: name, range).flatMap(Codec.init(rawValue:))
        source = Self.best(Self.sources, in: name, range).flatMap(Source.init(rawValue:))
        if source == nil, name.lowercased().hasSuffix(".iso") { source = .disc }
        frameRate = Self.frameRate(name, range)
    }

    public var isEmpty: Bool { self == MediaTags() }

    /// The best of each kind across several names: a show's page sums up its line's episodes this way, so a line with
    /// a 4K copy of each episode beside the 1080p one reads 4K.
    public static func best(_ all: some Sequence<MediaTags>) -> MediaTags {
        all.reduce(into: MediaTags()) { result, tags in
            result.resolution = max(result.resolution, tags.resolution)
            result.dynamicRange = max(result.dynamicRange, tags.dynamicRange)
            result.audio = max(result.audio, tags.audio)
            result.codec = max(result.codec, tags.codec)
            result.source = max(result.source, tags.source)
            result.frameRate = max(result.frameRate, tags.frameRate)
        }
    }

    private static func max<T: Comparable>(_ a: T?, _ b: T?) -> T? {
        guard let a else { return b }
        guard let b else { return a }
        return Swift.max(a, b)
    }

    /// The badges, most wanted first: a row that runs out of room drops them from the end (resolution and range stay).
    /// Every kind the name gives; `MediaBadgeSetting.shown` leaves out the kinds the viewer turned off.
    public var badges: [MediaBadge] {
        var badges: [MediaBadge] = []
        if let resolution { badges.append(MediaBadge(kind: .resolution, text: resolution.label)) }
        if let dynamicRange { badges.append(MediaBadge(kind: .dynamicRange, text: dynamicRange.label, short: dynamicRange.shortLabel)) }
        if let audio { badges.append(MediaBadge(kind: .audio, text: audio.label, short: audio.shortLabel)) }
        if let frameRate { badges.append(MediaBadge(kind: .frameRate, text: "\(frameRate)FPS")) }
        if let source { badges.append(MediaBadge(kind: .source, text: source.label)) }
        if let codec { badges.append(MediaBadge(kind: .codec, text: codec.label)) }
        return badges
    }

    // MARK: Reading names

    /// Words a name can carry without a Latin letter.
    private static let chineseWords = ["杜比", "全景声", "全景聲", "菁彩", "原盘", "原盤", "帧", "幀"]

    /// One kind's values in one pattern, a group for each.
    private struct Kind {
        let pattern: NSRegularExpression
        let count: Int
        /// The highest value any match gives.
        func best(in name: String, _ range: NSRange) -> Int? {
            var best: Int?
            for match in pattern.matches(in: name, range: range) {
                for group in 1..<match.numberOfRanges where match.range(at: group).location != NSNotFound {
                    best = Swift.max(best ?? 0, count + 1 - group)
                    break
                }
            }
            return best
        }
    }

    private static func best(_ kind: Kind, in name: String, _ range: NSRange) -> Int? { kind.best(in: name, range) }

    /// `values[i]` is the pattern of raw value i + 1, as a word of its own: `S01E04K` or `24K纯金` isn't 4K, HDRip isn't
    /// HDR. Sound tags may run into their channels (DDP5.1, AV3A5.1.4, TrueHD7.1), so only a letter ends those. The
    /// pattern tries the highest value first: at one place the first alternative that fits wins, and HDR10+ would
    /// otherwise stop at HDR10, DTS-HD at DTS.
    private static func kind(_ values: [String], digitsMayFollow: Bool = false) -> Kind {
        let after = digitsMayFollow ? #"(?![A-Z])"# : #"(?![A-Z0-9])"#
        let body = values.reversed().map { "(" + $0 + ")" }.joined(separator: "|")
        let pattern = try! NSRegularExpression(pattern: #"(?<![A-Z0-9])(?:"# + body + ")" + after, options: .caseInsensitive)
        return Kind(pattern: pattern, count: values.count)
    }

    /// A line count may carry the frame rate (2160p60).
    private static let resolutions = kind([
        #"480[PI]"#, #"720[PI]"#, #"1080[PI]"#, #"2K|1440[PI]"#, #"4K|UHD|2160[PI]"#, #"8K|4320[PI]"#,
    ].map { $0.replacingOccurrences(of: "[PI]", with: "[PI](?:[0-9]{2,3})?") })
    private static let ranges = kind([
        #"HDR"#, #"HLG"#, #"HDR10"#, #"HDR[ ._-]?Vivid|菁彩HDR"#, #"HDR10(?:\+|Plus)"#,
        #"DV|DoVi|Dolby[ ._-]?Vision|杜比视界|杜比視界"#,
    ])
    private static let audios = kind([
        #"DTS"#, #"DDP|DD\+|E-?AC-?3|Dolby[ ._-]?Digital[ ._-]?Plus"#, #"Audio[ ._-]?Vivid|AV3A|菁彩声|菁彩聲"#,
        #"True[ ._-]?HD"#, #"DTS[ ._-]?HD(?:[ ._-]?MA)?"#, #"DTS[ ._:-]?X"#, #"Atmos|全景声|全景聲"#,
    ], digitsMayFollow: true)
    private static let codecs = kind([#"[HX]\.?264|AVC"#, #"VP9"#, #"[HX]\.?265|HEVC"#, #"AV1"#])
    private static let sources = kind([#"原盘|原盤|BDMV|Blu-?ray[ ._-]?Disc"#, #"(?:BD)?REMUX"#])
    /// 60fps, 60 FPS, 60帧, 2160p60; not the 97 of 29.97fps.
    private static let rates = try! NSRegularExpression(
        pattern: #"(?<![0-9])(?<![0-9]\.)([0-9]{2,3})\s?(?:fps|帧|幀)(?![A-Z])|(?<![0-9])(?:4320|2160|1440|1080|720)p(50|60|120)(?![0-9])"#,
        options: .caseInsensitive)

    private static func frameRate(_ name: String, _ range: NSRange) -> Int? {
        var best: Int?
        for match in rates.matches(in: name, range: range) {
            let group = match.range(at: 1).location != NSNotFound ? 1 : 2
            guard let found = Range(match.range(at: group), in: name), let rate = Int(name[found]), (48...240).contains(rate) else { continue }
            best = Swift.max(best ?? 0, rate)
        }
        return best
    }
}

/// One badge: its word, and a shorter one for a tight row (Dolby Vision, DV).
public struct MediaBadge: Hashable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case resolution, dynamicRange, audio, frameRate, source, codec
        public var id: String { rawValue }
        /// The kind's name in Settings, as the player's tag kinds are named.
        public var title: String {
            switch self {
            case .resolution: L10n.text("Resolution")
            case .dynamicRange: L10n.text("Dynamic Range")
            case .audio: L10n.text("Audio")
            case .frameRate: L10n.text("Frame Rate")
            case .source: L10n.text("Disc and Remux")
            case .codec: L10n.text("Video Format")
            }
        }
        /// A badge of this kind as an example, beside its switch in Settings.
        public var sample: String {
            switch self {
            case .resolution: "4K"
            case .dynamicRange: "Dolby Vision"
            case .audio: "Dolby Atmos"
            case .frameRate: "60FPS"
            case .source: "REMUX"
            case .codec: "H.265"
            }
        }
    }
    public let kind: Kind
    public let text: String
    public let short: String
    public var id: String { kind.rawValue + text }
    public init(kind: Kind, text: String, short: String? = nil) {
        self.kind = kind; self.text = text; self.short = short ?? text
    }
}

/// Settings › Appearance › Media Badges. On unless turned off: the badges only show what a name already says.
/// Each kind is on until the viewer turns it off there, so a kind added later arrives on, as with Rating Sources.
public enum MediaBadgeSetting {
    public static let key = "showsMediaBadges"
    /// The kinds turned off, comma-separated ("codec,frameRate"); empty shows them all.
    public static let hiddenKey = "mediaBadges.hiddenKinds"
    /// A custom badge pack's address (the Rex/UZN JSON shape `BadgePack` reads); empty draws the built-in words.
    /// Kept apart from the player's pack, so the two surfaces can wear different packs.
    public static let packKey = "mediaBadges.badgePack"
    /// The pack address a saved text names: HTTPS only, since a pack is fetched and its pictures drawn wherever
    /// badges show; anything else (or empty) means the built-in badges.
    public static func packURL(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme == "https", url.host() != nil else { return nil }
        return url
    }
    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: key) as? Bool ?? true }

    /// The kinds a saved list names; unknown names are skipped.
    public static func hidden(_ text: String) -> Set<MediaBadge.Kind> {
        Set(text.split(separator: ",").compactMap { MediaBadge.Kind(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    }
    public static func hidden(in defaults: UserDefaults = .standard) -> Set<MediaBadge.Kind> {
        hidden(defaults.string(forKey: hiddenKey) ?? "")
    }
    /// The saved list for `hidden`, in the badges' order.
    public static func text(_ hidden: Set<MediaBadge.Kind>) -> String {
        MediaBadge.Kind.allCases.filter(hidden.contains).map(\.rawValue).joined(separator: ",")
    }
    /// The badges left once the viewer's choices are applied.
    public static func shown(_ badges: [MediaBadge], hidden: Set<MediaBadge.Kind>) -> [MediaBadge] {
        hidden.isEmpty ? badges : badges.filter { !hidden.contains($0.kind) }
    }
    public static func shown(_ badges: [MediaBadge], in defaults: UserDefaults = .standard) -> [MediaBadge] {
        shown(badges, hidden: hidden(in: defaults))
    }
}

extension MediaTags.Resolution {
    public var label: String {
        switch self {
        case .sd: "480P"
        case .hd: "720P"
        case .fullHD: "1080P"
        case .qhd: "2K"
        case .uhd: "4K"
        case .uhd8K: "8K"
        }
    }
}

extension MediaTags.DynamicRange {
    public var label: String {
        switch self {
        case .hdr: "HDR"
        case .hlg: "HLG"
        case .hdr10: "HDR10"
        case .hdrVivid: "HDR Vivid"
        case .hdr10Plus: "HDR10+"
        case .dolbyVision: "Dolby Vision"
        }
    }
    var shortLabel: String? {
        switch self {
        case .dolbyVision: "DV"
        case .hdrVivid: "HDR"
        default: nil
        }
    }
}

extension MediaTags.Audio {
    public var label: String {
        switch self {
        case .dts: "DTS"
        case .ddPlus: "DD+"
        case .audioVivid: "Audio Vivid"
        case .trueHD: "TrueHD"
        case .dtsHD: "DTS-HD"
        case .dtsX: "DTS:X"
        case .atmos: "Dolby Atmos"
        }
    }
    var shortLabel: String? {
        switch self {
        case .atmos: "Atmos"
        case .audioVivid: "AV3A"
        default: nil
        }
    }
}

extension MediaTags.Codec {
    public var label: String {
        switch self {
        case .h264: "H.264"
        case .vp9: "VP9"
        case .h265: "H.265"
        case .av1: "AV1"
        }
    }
}

extension MediaTags.Source {
    public var label: String {
        switch self {
        case .disc: L10n.text("Disc")
        case .remux: "REMUX"
        }
    }
}

/// A tag's values in their order: the higher the better.
public protocol MediaTagRank: RawRepresentable, Comparable where RawValue == Int {}

extension MediaTagRank {
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
