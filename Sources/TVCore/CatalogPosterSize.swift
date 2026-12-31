import Foundation

/// How big a source's page draws its covers (#1889), chosen in the page's More menu and shared by every source. Medium
/// is the grid as it was. On an iPhone, Large is two posters to a row, Medium three and Small four.
public enum CatalogPosterSize: String, CaseIterable, Identifiable, Sendable {
    case large, medium, small
    public static let key = "site.videos.posterSize"
    public var id: String { rawValue }

    /// The narrowest a cover may be, from the width the platform's grids use for covers of that shape.
    public func minimumWidth(standard: Double) -> Double {
        switch self {
        case .large: (standard * 1.35).rounded()
        case .medium: standard
        case .small: (standard * 0.73).rounded()
        }
    }
}
