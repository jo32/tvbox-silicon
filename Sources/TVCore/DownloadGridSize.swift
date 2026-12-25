import Foundation

/// How Offline Cache draws its posters (#9773): the same Large / Medium / Small sizes as Discover's See All pages.
/// Large is two to a row on every iPhone, Medium three and Small four, so each choice looks different.
public enum DownloadGridSize: String, CaseIterable, Identifiable, Sendable {
    case large, medium, small
    public static let key = "downloads.gridSize"
    public var id: String { rawValue }

    /// The narrowest a poster may be, matching Discover's See All grid: Large is a little wider than the rail's
    /// poster so two fit on the widest phones; Medium and Small are 96 and 72.
    public func minimumWidth(posterWidth: Double) -> Double {
        switch self {
        case .large: posterWidth + 14
        case .medium: 96
        case .small: 72
        }
    }

    /// Gap between posters: Small packs tighter, as Discover's Small does.
    public func spacing(standard: Double) -> Double {
        self == .small ? 10 : standard
    }

    /// Posters to a row, as an adaptive grid fits them: the page's width less its gutters, with the grid's gap.
    public func columns(pageWidth: Double, gutter: Double, posterWidth: Double, spacing: Double) -> Int {
        let inner = pageWidth - gutter * 2
        let gap = self.spacing(standard: spacing)
        let minimum = minimumWidth(posterWidth: posterWidth)
        return max(1, Int((inner + gap) / (minimum + gap)))
    }
}
