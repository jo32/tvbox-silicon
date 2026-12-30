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

/// The places in the Music page's My Library, in the listener's own order (#10917). Kept as the shelves' order is, so a
/// place that is away for now (no liked songs left) comes back where it was.
public enum MusicLibraryOrder {
    public static let key = "music.library.order"

    public static func arrange<Item>(_ items: [Item], saved: String, id: (Item) -> String) -> [Item] {
        let order = MusicBrowse.shelfOrder(saved)
        guard !order.isEmpty else { return items }
        let byID = Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        return RowOrder.arrange(order, defaults: items.map(id)).compactMap { byID[$0] }
    }

    public static func storing(_ ids: [String], preserving saved: String) -> String {
        MusicBrowse.storingShelfOrder(ids, preserving: saved)
    }
}
