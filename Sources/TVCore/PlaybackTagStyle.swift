import Foundation

/// How the video's tags over the seek bar look (#3935): plain type as MiraPlay draws them, each on a dark capsule, or
/// each on a capsule colored by what it tells; at one of three sizes; and which of them show. Kept in user defaults,
/// read by the player on every platform.
public struct PlaybackTagStyle: Equatable, Sendable {
    public enum Look: String, CaseIterable, Identifiable, Sendable {
        /// White type on the controls' scrim, as before.
        case plain
        /// Each tag on a dark glassy capsule.
        case capsules
        /// Each tag on a capsule colored by its kind.
        case colors
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .plain: L10n.text("Plain")
            case .capsules: L10n.text("Capsules")
            case .colors: L10n.text("Colorful")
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

    public var look: Look
    public var size: Size
    public var hidden: Set<Kind>

    public init(look: Look = .plain, size: Size = .standard, hidden: Set<Kind> = []) {
        self.look = look; self.size = size; self.hidden = hidden
    }

    /// The style saved in `defaults`, or the standard one.
    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(look: defaults.string(forKey: lookKey).flatMap(Look.init) ?? .plain,
             size: defaults.string(forKey: sizeKey).flatMap(Size.init) ?? .standard,
             hidden: hidden(defaults.string(forKey: hiddenKey) ?? ""))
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
