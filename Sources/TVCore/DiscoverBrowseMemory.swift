import Foundation

/// The sort a Discover genre, studio or network page was last left on, so that the next one opens with it (#7629):
/// every page opened on Popularity, and a viewer who reads by rating or by date picked it again each time.
///
/// One choice for every such page, kept in the open profile's defaults (`Profiles.currentDefaults`) beside the catalog
/// search's filters (`DiscoverSearchMemory`), so each profile keeps its own. Incognito (#3021) keeps nothing new: a sort
/// picked there sorts that page only, while one kept before still comes back. Going back to Popularity, the pages'
/// usual order, forgets the choice instead of keeping it.
///
/// A kept value this version doesn't offer (a newer or older app's, or damaged) is passed over, not removed: the page
/// opens on Popularity, and the next sort picked replaces it.
public enum DiscoverBrowseMemory {
    public static let key = "discover.browse.sort"

    /// The order the pages open on when nothing is kept, and the one that keeps nothing.
    public static let standard = "popularity.desc"

    /// A sort the pages offer: the catalog's `sort` parameter, and the localization key of its label.
    public struct Sort: Hashable, Sendable, Identifiable {
        public let value: String
        public let label: String
        public var id: String { value }
    }

    /// The sorts the pages offer, in menu order.
    public static let sorts = [
        Sort(value: "popularity.desc", label: "Popularity ↓"), Sort(value: "vote_average.desc", label: "Rating ↓"),
        Sort(value: "vote_count.desc", label: "Most Votes"), Sort(value: "date.desc", label: "Newest First"),
        Sort(value: "date.asc", label: "Oldest First"),
    ]

    /// Whether the pages offer `sort`.
    public static func offers(_ sort: String) -> Bool { sorts.contains { $0.value == sort } }

    /// The sort to open a page on: the kept one when the pages still offer it, otherwise `standard`.
    public static func sort(in defaults: UserDefaults) -> String {
        guard let kept = defaults.string(forKey: key), offers(kept) else { return standard }
        return kept
    }

    /// Keeps `sort` for the next page. `standard` forgets what was kept; a sort the pages don't offer writes nothing,
    /// and in Incognito nothing is written or forgotten, so what was kept stays.
    public static func save(_ sort: String, in defaults: UserDefaults, incognito: Incognito = .shared) {
        guard incognito.remembers, offers(sort) else { return }
        if sort == standard { defaults.removeObject(forKey: key) } else { defaults.set(sort, forKey: key) }
    }
}
