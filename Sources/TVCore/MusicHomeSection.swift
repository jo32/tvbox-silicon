import Foundation

/// The Music page's sections on iPhone, iPad and the Mac, which the viewer can put in another order and switch off
/// (#9128), as Discover's shelves are. Continue Playing stays first: it is there only while there is something to resume.
public enum MusicHomeSection: String, CaseIterable, Identifiable, Sendable {
    case library, popular, videos, source, recent

    public static let orderKey = "music.home.sectionOrder"
    public static let hiddenKey = "music.home.hiddenSections"
    public var id: String { rawValue }
    /// The music source's own charts and playlists stay on the page: with them the source is chosen.
    public var canHide: Bool { self != .source }

    /// The sections in the saved order (comma-separated); one the order lacks goes after the section before it.
    public static func ordered(_ saved: String) -> [MusicHomeSection] {
        RowOrder.arrange(names(saved), defaults: allCases.map(\.rawValue)).compactMap(MusicHomeSection.init)
    }

    /// Those switched off. A section that can't be hidden never is, whatever is saved.
    public static func hidden(_ saved: String) -> Set<MusicHomeSection> {
        Set(names(saved).compactMap(MusicHomeSection.init).filter(\.canHide))
    }

    /// What the page shows, in order.
    public static func shown(order: String, hidden saved: String) -> [MusicHomeSection] {
        let hidden = hidden(saved)
        return ordered(order).filter { !hidden.contains($0) }
    }

    /// `saved` with `section` shown or not.
    public static func setting(_ section: MusicHomeSection, shown: Bool, in saved: String) -> String {
        var hidden = hidden(saved)
        if shown { hidden.remove(section) } else if section.canHide { hidden.insert(section) }
        return allCases.filter(hidden.contains).map(\.rawValue).joined(separator: ",")
    }

    private static func names(_ saved: String) -> [String] { saved.split(separator: ",").map(String.init) }
}
