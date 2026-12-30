import Foundation

/// How the video's tags over the seek bar look (#3935): plain type as MiraPlay draws them, each on a dark capsule,
/// each on a capsule colored by what it tells, or a badge pack's pictures in their place (#6001); at an adjustable
/// size; which of them show; and whether a badge pack's pictures sit on a glass tile each or alone (#6480).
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
        // Keep the three original raw values, so existing preferences and backups retain their exact sizes.
        // Extra steps use numeric percentages, ordered from smallest to largest for the TV settings action.
        case small, p90 = "90", p95 = "95", standard, p105 = "105", p110 = "110", p115 = "115", p120 = "120"
        case large, p130 = "130", p135 = "135", p140 = "140", p145 = "145", p150 = "150"
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .small: L10n.text("Small")
            case .standard: L10n.text("Standard")
            case .large: L10n.text("Large")
            default: percentTitle
            }
        }
        public var percentage: Double {
            switch self {
            case .small: 85
            case .standard: 100
            case .large: 125
            default: Double(rawValue) ?? 100
            }
        }
        public var percentTitle: String { scale.formatted(.percent.precision(.fractionLength(0))) }
        public static let percentageRange: ClosedRange<Double> = 85...150
        public static let percentageStep: Double = 5

        /// The slider writes only supported values. A non-finite value never becomes a saved preference.
        public static func nearest(to percentage: Double) -> Self {
            guard percentage.isFinite else { return .standard }
            let bounded = min(max(percentage, percentageRange.lowerBound), percentageRange.upperBound)
            return allCases.min { abs($0.percentage - bounded) < abs($1.percentage - bounded) } ?? .standard
        }

        /// The tags' type, pictures, padding and spacing are the standard ones times this.
        public var scale: Double { percentage / 100 }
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
    /// A size a player layout asks for in place of the viewer's.
    public var zoom: Double?
    /// The tags' type, pictures, padding and spacing are the standard ones times this.
    public var scale: Double { zoom ?? size.scale }

    /// What a player layout changes about the tags (ScriptAssets/player/guide.md); nil keeps what the viewer chose.
    public struct Change: Equatable, Sendable {
        public var look: Look?, tiles: Bool?, only: Set<Kind>?, zoom: Double?
        /// `Tags({ look, show }).size(points).glass(false)`; a tag's type is 13 points.
        public init?(_ options: [String: JSONValue]) {
            look = options["look"]?.string.flatMap(Look.init)
            if case .bool(let plain)? = options["plain"] { tiles = !plain }
            only = options["show"]?.array.map { Set($0.compactMap { $0.string.flatMap(Kind.init) }) }
            zoom = options["size"]?.number.map { min(60, max(6, $0)) / 13 }
            if look == nil, tiles == nil, only == nil, zoom == nil { return nil }
        }
    }
    public func changed(by change: Change?) -> Self {
        guard let change else { return self }
        var next = self
        if let look = change.look { next.look = look }
        if let tiles = change.tiles { next.badgeBackground = tiles }
        if let only = change.only { next.hidden = Set(Kind.allCases).subtracting(only) }
        if let zoom = change.zoom { next.zoom = zoom }
        return next
    }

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
