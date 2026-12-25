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
        let numbers = names.map(CatalogDanmakuMatcher.episodeNumber)
        let known = numbers.compactMap { $0 }
        if known.count * 2 >= names.count, Set(known).count == known.count {
            return names.indices.filter { index in numbers[index].map(range.contains) ?? false }
        }
        return names.indices.filter { range.contains($0 + 1) }
    }
}
