import Foundation

/// The curve an effect turn plays with. Kept beside its duration so a mode reads its whole motion from one place.
public enum NovelTurnCurve: String, Sendable {
    case easeOut, easeInOut, smooth
}

/// One mode's motion, measured from the two reference recordings: the ripple crosses the page in about 0.24 s
/// with three waves spreading from the touch, the ink bleeds in over about 0.42 s with a soft edge. Slide and
/// cover keep the reader's 0.30 s; UIKit's curl plays its own. The gesture numbers are the reader's own, so
/// every mode answers the same drag and the same tap zones.
public struct NovelTurnTiming: Equatable, Sendable {
    public let duration: Double
    public let curve: NovelTurnCurve
    /// Concentric waves drawn over a ripple turn.
    public let waves: Int
    /// How far the revealing circle grows, as a multiple of the page's diagonal.
    public let spread: Double
    /// Softness of the ink's edge, in points.
    public let inkBlur: Double
    /// A drag must pass this fraction of the page width to commit a turn.
    public let commitFraction: Double
    /// The drag's minimum distance, in points.
    public let minimumDistance: Double

    public init(duration: Double, curve: NovelTurnCurve, waves: Int = 0, spread: Double = 1,
                inkBlur: Double = 0, commitFraction: Double = 0.3, minimumDistance: Double = 14) {
        self.duration = duration
        self.curve = curve
        self.waves = waves
        self.spread = spread
        self.inkBlur = inkBlur
        self.commitFraction = commitFraction
        self.minimumDistance = minimumDistance
    }
}

/// How a page turns in the novel reader. The modes sit side by side in the reader's settings; the saved raw
/// value is read at launch, so an unknown value falls back to the slide the reader always used.
public enum NovelTurnStyle: String, CaseIterable, Identifiable, Sendable {
    case slide, curl, cover, ripple, ink
    /// No animation (#8191, #6621).
    case instant = "none"

    public var id: String { rawValue }

    /// UIKit's curl takes the finger; every other mode keeps the reader's own swipe and tap zones.
    public var usesUIKitPager: Bool { self == .curl }
    /// Modes that reveal the next page with an effect instead of sliding the current one away.
    public var usesEffect: Bool { self == .cover || self == .ripple || self == .ink }

    public var timing: NovelTurnTiming {
        switch self {
        case .slide, .curl, .cover, .instant:
            NovelTurnTiming(duration: 0.30, curve: self == .cover ? .easeOut : .smooth)
        case .ripple:
            NovelTurnTiming(duration: 0.24, curve: .easeOut, waves: 3, spread: 1.20)
        case .ink:
            NovelTurnTiming(duration: 0.42, curve: .easeInOut, spread: 1.25, inkBlur: 18)
        }
    }

    /// The saved choice. `novel.curl` was a Bool before the modes were named; read it once when the new
    /// key is unset, so an existing curl reader keeps curling and everyone else keeps sliding.
    public static func restore(_ raw: String?, legacyCurl: Bool) -> NovelTurnStyle {
        raw.flatMap(Self.init(rawValue:)) ?? (legacyCurl ? .curl : .slide)
    }
}
