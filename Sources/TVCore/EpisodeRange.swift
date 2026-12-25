import Foundation

/// A run of episodes to cache, by the first one's number and how many (#9799): a short drama has hundreds, too many to
/// tick one by one.
public enum EpisodeRange {
    /// Where the episodes from number `first` on, at most `count` of them, are in `names`, in the list's order. By the
    /// numbers in their names when most have one and none repeats, whichever way the list runs; otherwise by their place
    /// in the list, counted from 1.
    public static func indices(in names: [String], from first: Int, count: Int) -> [Int] {
        guard first > 0, count > 0 else { return [] }
        let last = first.addingReportingOverflow(count - 1)
        let range = first...(last.overflow ? Int.max : last.partialValue)
        if let numbers = numbers(in: names) {
            return names.indices.filter { index in numbers[index].map(range.contains) ?? false }
        }
        return names.indices.filter { range.contains($0 + 1) }
    }

    /// Whether the names' own numbers decide. If not, "episode 1" is the first in the list, which may be another season's
    /// or the newest: the page has to say so.
    public static func goesByNumber(_ names: [String]) -> Bool { numbers(in: names) != nil }

    private static func numbers(in names: [String]) -> [Int?]? {
        let numbers = names.map(CatalogDanmakuMatcher.episodeNumber)
        let known = numbers.compactMap { $0 }
        return known.count * 2 >= names.count && Set(known).count == known.count ? numbers : nil
    }
}
