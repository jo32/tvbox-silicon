import CoreGraphics
import Foundation

/// Windowed Mac store chrome (#10255). The store page can sit under the toolbar; these overlaps
/// are the padding that keeps the title, price, Buy and switch controls inside the visible window.
public enum StoreMacChrome {
    public struct Overlap: Equatable, Sendable {
        public var top: CGFloat
        public var bottom: CGFloat
        public init(top: CGFloat, bottom: CGFloat) {
            self.top = top
            self.bottom = bottom
        }
    }

    /// AppKit coordinates, origin at the bottom left. `view` is the store page in the window;
    /// `layout` is the window's content layout, the rectangle the toolbar does not cover.
    public static func overlap(viewMinY: CGFloat, viewMaxY: CGFloat, layoutMinY: CGFloat, layoutMaxY: CGFloat) -> Overlap {
        Overlap(top: max(0, viewMaxY - layoutMaxY), bottom: max(0, layoutMinY - viewMinY))
    }
}
