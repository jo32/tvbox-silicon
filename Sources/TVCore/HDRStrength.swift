import Foundation

/// How strongly SDR to HDR lifts the highlights (#3882): Low, Medium or High. Medium is the curve the conversion has
/// always used (#3494). Only the brightest part of the picture moves: below the knee, SDR light keeps its place under
/// HDR reference white (BT.2408, 203 of 1,000 nits), so faces and skies look the same at every strength, and above it
/// the lift grows with the square of the distance past the knee, up to SDR peak white.
public enum HDRStrength: String, CaseIterable, Identifiable, Sendable {
    case low, medium, high

    public static let key = "videoSDRToHDRStrength"
    public static let standard = HDRStrength.medium
    /// HDR reference white as a share of the HDR peak: 203 of 1,000 nits.
    public static let referenceWhite: Float = 0.203

    public var id: String { rawValue }

    /// A stored value that isn't a strength is Medium, what the conversion did before there was a choice.
    public static func stored(_ raw: String?) -> HDRStrength { raw.flatMap(HDRStrength.init(rawValue:)) ?? standard }

    public var title: String {
        switch self {
        case .low: L10n.text("Low")
        case .medium: L10n.text("Medium")
        case .high: L10n.text("High")
        }
    }

    /// SDR display light (0...1) where the lift starts: lower takes more of the picture's bright part along.
    public var knee: Float {
        switch self {
        case .low: 0.6
        case .medium: 0.5
        case .high: 0.4
        }
    }

    /// How far SDR peak white goes above reference white, as a share of the rest of the way to the HDR peak.
    public var lift: Float {
        switch self {
        case .low: 0.2
        case .medium: 0.35
        case .high: 0.6
        }
    }

    /// The converter shader's `curve` parameter: knee, lift, reference white, unused.
    public var curve: SIMD4<Float> { SIMD4(knee, lift, Self.referenceWhite, 0) }

    /// The display light, as a share of the HDR peak, that SDR display light `luminance` (0...1) becomes: the shader's
    /// own formula, for tests and notes.
    public func target(_ luminance: Float) -> Float {
        let light = min(max(luminance, 0), 1)
        let past = max(0, (light - knee) / (1 - knee))
        return Self.referenceWhite * light + (1 - Self.referenceWhite) * lift * past * past
    }

    /// Where SDR peak white lands on a 1,000-nit screen: about 360, 480 and 680 nits.
    public var peakNits: Int { Int((target(1) * 1000).rounded()) }
}
