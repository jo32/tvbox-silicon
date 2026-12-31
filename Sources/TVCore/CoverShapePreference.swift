import Foundation

/// Settings › Appearance › Cover Shape (#4948): what shape a source's lists draw their covers. Automatic (the default)
/// is how lists were laid out before: what the source says (`CoverShape.ratio(style:)`), else what the first covers to
/// load show (`CoverSampler`), else posters. Some sources' covers are wide video stills but say nothing and load
/// slowly or unevenly, so their lists stayed posters and every still was cut to its middle strip; Landscape lays
/// those lists out with wide covers whatever they say.
public enum CoverShapePreference: String, CaseIterable, Sendable {
    case automatic
    case landscape
    case landscapeFill

    public static let key = "lists.coverShape"
    /// The shape Landscape uses when nothing says how wide the covers are: a video still's 16:9.
    public static let landscapeShape = 16.0 / 9.0

    /// A stored value, Automatic for none or one this build doesn't know.
    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .automatic
    }

    /// The choice saved in `defaults`.
    public static func current(_ defaults: UserDefaults = .standard) -> Self {
        Self(stored: defaults.string(forKey: key))
    }

    /// Whether this choice lays lists out with wide landscape cards.
    public var isLandscape: Bool { self == .landscape || self == .landscapeFill }

    /// Whether portrait covers inside landscape cards should crop to fill the frame instead of letterboxing over a blurred fill (#10531).
    public var fillsFrame: Bool { self == .landscapeFill }

    /// The shape a list's grid draws, given the shape its source or first covers gave (nil when nothing did yet).
    /// Automatic keeps it, posters when there is none. Landscape keeps a wide shape the source gave (a 4:3 disc
    /// jacket stays 4:3) and turns anything else, posters and squares included, into 16:9.
    public func shape(_ found: Double?) -> Double {
        switch self {
        case .automatic:
            return found ?? CoverShape.poster
        case .landscape, .landscapeFill:
            guard let found, found > 1 else { return Self.landscapeShape }
            return found
        }
    }

    /// The aspect ratio passed to cover letterboxing, or nil when landscape cards should crop to fill the frame (#10531).
    public func letterboxShape(for frameShape: Double) -> Double? {
        fillsFrame && frameShape > 1 ? nil : frameShape
    }

    public func title(language: String? = nil) -> String {
        switch self {
        case .automatic: L10n.text("Automatic", language: language)
        case .landscape: L10n.text("Landscape Covers", language: language)
        case .landscapeFill: L10n.text("Landscape Covers (Fill)", language: language)
        }
    }
}
