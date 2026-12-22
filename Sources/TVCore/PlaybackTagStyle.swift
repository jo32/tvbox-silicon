import Foundation

/// How the video's tags over the seek bar look (#3935): plain type as MiraPlay draws them, each on a dark capsule,
/// each on a capsule colored by what it tells, or a badge pack's pictures in their place (#6001); at one of three
/// sizes; which of them show; and whether a badge pack's pictures sit on a glass tile each or alone (#6480).
/// Kept in user defaults, read by the player on every platform.
public struct PlaybackTagStyle: Equatable, Sendable {
    public enum Look: String, CaseIterable, Identifiable, Sendable {
        /// White type on the controls' scrim, as before.
        case plain
        /// Each tag on a dark glassy capsule.
        case capsules
        /// Each tag on a capsule colored by its kind.
        case colors
        /// A badge pack's pictures in place of the tags; the pack's address is kept beside the style.
        case badges
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .plain: L10n.text("Plain")
            case .capsules: L10n.text("Capsules")
            case .colors: L10n.text("Colorful")
            case .badges: L10n.text("Badges")
            }
        }
    }

    public enum Size: String, CaseIterable, Identifiable, Sendable {
        case small, standard, large
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .small: L10n.text("Small")
            case .standard: L10n.text("Standard")
            case .large: L10n.text("Large")
            }
        }
        /// The tags' type and spacing are the standard ones times this.
        public var scale: Double {
            switch self {
            case .small: 0.85
            case .standard: 1
            case .large: 1.25
            }
        }
    }

    /// What a tag tells, in the order the tags show.
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        /// HW or SW.
        case decoding
        /// HDR10, DV P8, SDR→HDR.
        case range
        /// H265.
        case codec
        /// 4K, and the upscaler after it.
        case resolution
        /// 24FPS, 24→60FPS.
        case frameRate
        /// 25Mbps.
        case bitrate
        /// 12.3GB.
        case fileSize
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .decoding: L10n.text("Hardware Decoding")
            case .range: L10n.text("Dynamic Range")
            case .codec: L10n.text("Video Format")
            case .resolution: L10n.text("Resolution")
            case .frameRate: L10n.text("Frame Rate")
            case .bitrate: L10n.text("Bitrate")
            case .fileSize: L10n.text("File Size")
            }
        }
        /// A tag of this kind as an example, for the style's preview.
        public var sample: String {
            switch self {
            case .decoding: "HW"
            case .range: "HDR10"
            case .codec: "H265"
            case .resolution: "4K"
            case .frameRate: "24FPS"
            case .bitrate: "25Mbps"
            case .fileSize: "12.3GB"
            }
        }
    }

    public static let lookKey = "player.tags.look"
    public static let sizeKey = "player.tags.size"
    /// The kinds turned off, comma-separated ("bitrate,fileSize"); empty shows them all.
    public static let hiddenKey = "player.tags.hidden"
    /// Whether each badge of a pack sits on its own glass tile (#6480): on, as before; off, the pictures alone with
    /// only a shadow to keep them readable over a bright frame. Unset or not a switch's value reads as on.
    public static let badgeBackgroundKey = "player.tags.badgeBackground"

    public var look: Look
    public var size: Size
    public var hidden: Set<Kind>
    /// The badges look's tiles (`badgeBackgroundKey`); the other looks draw their tags as they always have.
    public var badgeBackground: Bool

    public init(look: Look = .badges, size: Size = .standard, hidden: Set<Kind> = [], badgeBackground: Bool = true) {
        self.look = look; self.size = size; self.hidden = hidden; self.badgeBackground = badgeBackground
    }

    /// Whether a badge's picture is drawn on a tile: only in the badges look, and only while the tiles are on.
    public var badgeTiles: Bool { look == .badges && badgeBackground }

    /// The saved switch for the badges' tiles: a missing value, or one a switch can't hold (text from a damaged or
    /// hand-edited backup, say), keeps the tiles the player always drew. The player and Settings both read it here,
    /// so the page never shows the tiles one way while the player draws them the other.
    public static func badgeBackground(_ stored: Any?) -> Bool {
        (stored as? Bool) ?? true
    }

    /// The look in force for a saved look and badge-pack address. A look the viewer picked stands, so picking plain,
    /// capsules or colors shows the tags again without deleting the pack's address (#6001). Before badges were a
    /// look, a pack address (the default one included) replaced the tags whatever look was saved; a viewer who
    /// never picked a look keeps the badges they see now, and one who cleared the address keeps the plain tags.
    public static func look(stored: String?, badgeAddress: String?) -> Look {
        if let stored, let look = Look(rawValue: stored) { return look }
        let address = (badgeAddress ?? BadgePack.defaultAddress).trimmingCharacters(in: .whitespacesAndNewlines)
        return address.isEmpty ? .plain : .badges
    }

    /// The style saved in `defaults`, or the standard one.
    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(look: look(stored: defaults.string(forKey: lookKey), badgeAddress: defaults.string(forKey: BadgePack.addressKey)),
             size: defaults.string(forKey: sizeKey).flatMap(Size.init) ?? .standard,
             hidden: hidden(defaults.string(forKey: hiddenKey) ?? ""),
             badgeBackground: badgeBackground(defaults.object(forKey: badgeBackgroundKey)))
    }

    /// The kinds a saved list names; unknown names are skipped.
    public static func hidden(_ text: String) -> Set<Kind> {
        Set(text.split(separator: ",").compactMap { Kind(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    }

    /// The saved list for `hidden`, in the tags' order.
    public static func text(_ hidden: Set<Kind>) -> String {
        Kind.allCases.filter(hidden.contains).map(\.rawValue).joined(separator: ",")
    }

    /// The tags that show.
    public func shown(_ tags: [PlaybackInfo.Tag]) -> [PlaybackInfo.Tag] {
        tags.filter { !hidden.contains($0.kind) }
    }

    /// Every kind as an example tag, for the preview.
    public static var samples: [PlaybackInfo.Tag] { Kind.allCases.map { PlaybackInfo.Tag($0, $0.sample) } }
}
