import Foundation

/// One entry of mpv's `track-list`: an audio, video or subtitle stream of the file playing, with what the player's
/// menus show for it. Its `label` names it the way the AVPlayer menus do (`TrackLabel`), so a pick remembered in one
/// engine (`AudioChoice`, `SubtitleChoice`) is found again in the other.
public struct MPVTrack: Decodable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Decodable, Sendable { case video, audio, sub, unknown }

    /// mpv's id within its kind: the value of `aid` or `sid`.
    public let id: Int
    public let kind: Kind
    public let title: String?
    /// The container's language code: "chi", "eng".
    public let lang: String?
    /// FFmpeg's codec name: "eac3", "hdmv_pgs_subtitle".
    public let codec: String?
    /// FFmpeg's profile name: "DTS-HD MA".
    public let profile: String?
    public let channels: Int?
    public let isDefault: Bool
    public let forced: Bool
    public let external: Bool
    public let selected: Bool
    /// A picture-based subtitle (PGS, VobSub).
    public let image: Bool
    /// The container marks it for the deaf and hard of hearing (SDH).
    public var hearingImpaired = false

    enum CodingKeys: String, CodingKey {
        case id, type, title, lang, codec, selected, forced, external, image
        case hearingImpaired = "hearing-impaired"
        case profile = "codec-profile", channels = "demux-channel-count", isDefault = "default"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        kind = Kind(rawValue: (try? container.decode(String.self, forKey: .type)) ?? "") ?? .unknown
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        lang = try? container.decodeIfPresent(String.self, forKey: .lang)
        codec = try? container.decodeIfPresent(String.self, forKey: .codec)
        profile = try? container.decodeIfPresent(String.self, forKey: .profile)
        channels = try? container.decodeIfPresent(Int.self, forKey: .channels)
        isDefault = (try? container.decodeIfPresent(Bool.self, forKey: .isDefault)) ?? false
        forced = (try? container.decodeIfPresent(Bool.self, forKey: .forced)) ?? false
        external = (try? container.decodeIfPresent(Bool.self, forKey: .external)) ?? false
        selected = (try? container.decodeIfPresent(Bool.self, forKey: .selected)) ?? false
        image = (try? container.decodeIfPresent(Bool.self, forKey: .image)) ?? false
        hearingImpaired = (try? container.decodeIfPresent(Bool.self, forKey: .hearingImpaired)) ?? false
    }

    /// A track another engine lists (AetherEngine), in mpv's terms: `id` is the engine's id for it, `codec` FFmpeg's name.
    public init(id: Int, kind: Kind, title: String? = nil, lang: String? = nil, codec: String? = nil, profile: String? = nil,
                channels: Int? = nil, isDefault: Bool = false, forced: Bool = false, external: Bool = false,
                selected: Bool = false, image: Bool = false) {
        self.id = id; self.kind = kind; self.title = title; self.lang = lang; self.codec = codec; self.profile = profile
        self.channels = channels; self.isDefault = isDefault; self.forced = forced; self.external = external
        self.selected = selected; self.image = image
    }

    /// The tracks in mpv's JSON `track-list`; empty when it can't be read.
    public static func list(_ json: String?) -> [MPVTrack] {
        guard let data = json?.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([MPVTrack].self, from: data)) ?? []
    }

    /// Its language as a BCP 47 tag ("zh", "en"), the way the repackager names it to AVPlayer; nil without one.
    public var language: String? { lang.flatMap(RemuxPlan.languageTag) }

    /// "E-AC-3 5.1", "DTS-HD MA 7.1", "PGS"; nil when mpv names no codec.
    public var format: String? {
        guard let codec, !codec.isEmpty else { return nil }
        var name = RemuxPlan.codecName(codec)
        if codec == "dts", let profile, profile.hasPrefix("DTS") { name = profile }
        guard kind == .audio, let channels, channels > 0 else { return name }
        return "\(name) \(RemuxPlan.layout(channels))"
    }

    /// What `TrackLabel` names it by: the language's name, its title and its format.
    public var label: TrackLabel.Option {
        let language = language
        let languageName = language.flatMap { Locale.current.localizedString(forIdentifier: $0) }
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = languageName ?? (title?.isEmpty == false ? title! : format ?? "\(id)")
        // Forced and SDH as the container marks them, besides what the title names (#6818).
        var kind = TrackKind.named(title)
        if forced { kind.insert(.forced) }
        if hearingImpaired { kind.insert(.sdh) }
        return TrackLabel.Option(displayName: displayName, language: language, title: title?.isEmpty == false ? title : nil, format: format,
                                 kind: kind)
    }

    /// The menus' names for `tracks`, in order: `TrackLabel.names`, so two alike get " (2)".
    public static func names(_ tracks: [MPVTrack]) -> [String] { TrackLabel.names(tracks.map(\.label)) }
}
