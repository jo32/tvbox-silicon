import Foundation

/// Watch Now's featured title (#6131): keep the artwork when available, or always show the title as text.
public enum WatchNowHeroTitle: String, CaseIterable, Sendable {
    case logo, text

    public static let key = "watchNow.heroTitle"

    /// Missing or unknown choices retain the existing artwork-first behavior.
    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .logo
    }

    public static func current(_ defaults: UserDefaults = .standard) -> Self {
        Self(stored: defaults.string(forKey: key))
    }

    /// Nil uses the hero's existing text layout; no change to matching, covers or the other pages.
    public func preferredLogo(_ logo: URL?) -> URL? {
        self == .logo ? logo : nil
    }

    public func title(language: String? = nil) -> String {
        switch self {
        case .logo: L10n.text("Title Logo", language: language)
        case .text: L10n.text("Plain Title", language: language)
        }
    }
}
