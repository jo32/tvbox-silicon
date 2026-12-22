import Foundation

/// The geometry of the vertical manga reader's side scrubber (#8586). Kept as plain values so the
/// thumb size, the drag-to-position mapping and the scroll progress can be tested without a device.
public enum MangaScrubberGeometry {
    /// A thumb shorter than this is hard to grab on a long comic.
    public static let minimumThumb: Double = 40

    /// The thumb is the viewport/content share of the viewport, never below `minimumThumb`.
    public static func thumbHeight(viewport: Double, content: Double) -> Double {
        guard content > viewport, viewport > 0 else { return max(minimumThumb, viewport) }
        return max(minimumThumb, viewport / content * viewport)
    }

    /// Where a thumb centre dragged to `y` points, in 0...1. `trackHeight` is the usable travel plus
    /// the thumb's own height, so the thumb's top and bottom stay inside the track.
    public static func fraction(dragY: Double, thumbHeight: Double, trackHeight: Double) -> Double {
        let travel = trackHeight - thumbHeight
        guard travel > 0 else { return 0 }
        return min(1, max(0, (dragY - thumbHeight / 2) / travel))
    }

    /// How far a comic has been scrolled, in 0...1; 0 when nothing can scroll.
    public static func progress(offset: Double, content: Double, viewport: Double) -> Double {
        let travel = content - viewport
        guard travel > 0 else { return 0 }
        return min(1, max(0, offset / travel))
    }

    /// The scroll offset a scrub fraction asks for, clamped to the scrollable range.
    public static func offset(fraction: Double, content: Double, viewport: Double) -> Double {
        min(1, max(0, fraction)) * max(0, content - viewport)
    }
}
