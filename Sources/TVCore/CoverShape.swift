import Foundation
import Observation

/// The shape of a list's covers, width over height (#3622). Every grid drew 2:3 posters, and sources whose covers are
/// wide (16:9 video thumbnails, 3:2 disc jackets) came out cropped to an unreadable middle strip. A source can say so:
/// TVBox's `style` (`{"type": "rect", "ratio": 1.33}`) on the source, on a category or in a list answer, or CatPaw's
/// `ratio` on a category. Otherwise the first covers that load tell (`CoverSampler`).
public enum CoverShape {
    /// A poster's shape, what grids show when nothing says otherwise.
    public static let poster = 2.0 / 3.0
    /// A TVBox `style` object's ratio: nil without one, for a list or oval style, or for a ratio that makes no sense.
    public static func ratio(style: JSONValue?) -> Double? {
        guard let style = style?.object, (style["type"]?.string ?? "rect") == "rect" else { return nil }
        return ratio(style["ratio"])
    }
    /// A bare ratio, a number or its text, kept between a tall 1:2 and a wide 2:1.
    public static func ratio(_ value: JSONValue?) -> Double? {
        guard let ratio = value?.string.flatMap(Double.init), ratio.isFinite, ratio > 0 else { return nil }
        return min(max(ratio, 0.5), 2)
    }
}

/// Tells a list's cover shape from its first covers (#3622). Most covers wide makes the list landscape, at their
/// middle shape between 4:3 and 16:9; anything else keeps posters. It decides once, so the grid changes shape at most
/// one time as covers come in.
public struct CoverSampler: Equatable, Sendable {
    /// Wider than this is a landscape cover; a poster is 0.67, a square album 1.
    public static let wide = 1.2
    /// Covers to see before deciding (fewer when the list is shorter).
    public static let needed = 4
    private var samples: [String: Double] = [:]
    public private(set) var decided = false
    /// The landscape shape decided on; nil for posters, and until decided.
    public private(set) var ratio: Double?
    public init() {}
    public init(decided ratio: Double?) { decided = true; self.ratio = ratio }
    /// One cover's shape. `id` counts a cover once however often it loads; `listed` is how many titles the list has.
    public mutating func add(_ aspect: Double, id: String, listed: Int) {
        guard !decided, aspect.isFinite, aspect > 0 else { return }
        samples[id] = aspect
        guard samples.count >= min(Self.needed, max(listed, 1)) else { return }
        decided = true
        let wide = samples.values.filter { $0 >= Self.wide }.sorted()
        guard wide.count * 2 > samples.count else { return }
        ratio = min(max(wide[wide.count / 2], 4.0 / 3), 16.0 / 9)
    }
}

/// A page's cover shapes, per list it shows (a category, a search). What a list's covers showed is remembered while
/// the app runs, so going back to it lays it out at once.
@MainActor @Observable public final class CoverShapes {
    @ObservationIgnored private static var known: [String: Double?] = [:]
    @ObservationIgnored private var sampler = CoverSampler()
    @ObservationIgnored private var key = ""
    /// The shape the shown list's covers have; nil for posters or while undecided.
    public private(set) var sampled: Double?
    /// The shape pinned for this visit, decided once from what is already known when `show` runs and never
    /// changed by covers that sample in during the visit. A streaming search lays its grid out with one column
    /// structure throughout instead of re-laying out under the user's finger when covers decide (#6433).
    /// `sampled` still tracks the live decision for callers that want it.
    public private(set) var sessionShape: Double?
    public init() {}
    /// The list now shown; its covers are counted from here on.
    public func show(_ key: String) {
        guard key != self.key else { return }
        self.key = key
        if let ratio = Self.known[key] { sampler = CoverSampler(decided: ratio) } else { sampler = CoverSampler() }
        self.sessionShape = sampler.ratio
        if sampled != sampler.ratio { sampled = sampler.ratio }
    }
    /// A cover of list `key` loaded with this shape.
    public func add(_ aspect: Double, id: String, listed: Int, key: String) {
        guard key == self.key, !sampler.decided else { return }
        sampler.add(aspect, id: id, listed: listed)
        guard sampler.decided else { return }
        Self.known[key] = sampler.ratio
        if sampled != sampler.ratio { sampled = sampler.ratio }
    }
}
