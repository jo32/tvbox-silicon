import Foundation

/// How a live channel's lines are tried when choosing one (#8326): known fast lines first, then fair, slow, lines not
/// measured yet, and known failures last; lines of the same rank keep their order. Built only from answers
/// `ChannelProbe` already keeps (Check Lines, or the response times shown beside channels), so no extra request is
/// made and the result is predictable.
public enum LiveLineRanking {
    /// fast → fair → slow → not measured → failed.
    public static func rank(_ speed: ChannelProbe.Speed?) -> Int {
        guard let speed else { return 3 }
        switch speed {
        case .fast: return 0
        case .fair: return 1
        case .slow: return 2
        case .failed: return 4
        }
    }

    /// `lines` in the order to try them; equal ranks keep their original order.
    public static func ordered(_ lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> [Channel] {
        lines.enumerated().sorted { lhs, rhs in
            let left = rank(speed(lhs.element.url)), right = rank(speed(rhs.element.url))
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map { $0.element }
    }

    /// The original index of the line to try first: the best ranked line that has not failed. Lines not measured count
    /// as ordinary, so the first line is chosen when nothing was measured; nil when there are no lines or all failed.
    public static func preferredIndex(_ lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> Int? {
        let candidates = lines.indices.filter { speed(lines[$0].url) != .failed }
        return candidates.min { lhs, rhs in
            let left = rank(speed(lines[lhs].url)), right = rank(speed(lines[rhs].url))
            return left == right ? lhs < rhs : left < right
        }
    }

    /// The line a channel opens on (#8326): the remembered one, else for a live channel the fastest line already
    /// measured, else the first. A replay (catch-up) takes no part in the speed choice (#8326 review): the speeds were
    /// measured on the live addresses, not on the replay's, so it opens on the remembered line or its first one, and
    /// `speed` is not asked at all.
    public static func startIndex(remembered: Int?, lines: [Channel], replay: Bool,
                                  speed: (URL) -> ChannelProbe.Speed?) -> Int {
        if let remembered { return remembered }
        guard !replay else { return 0 }
        return preferredIndex(lines, speed: speed) ?? 0
    }

    /// The order to fall back on `candidates` after a line failed: for a live channel the fastest measured first
    /// (`orderedIndices`); for a replay `candidates` as they are, the playlist's order from the line that failed,
    /// without asking `speed`.
    public static func fallbackOrder(_ candidates: [Int], lines: [Channel], replay: Bool,
                                     speed: (URL) -> ChannelProbe.Speed?) -> [Int] {
        replay ? candidates : orderedIndices(candidates, lines: lines, speed: speed)
    }

    /// `indices` in the order to try them, with the same ranking as `ordered` and equal ranks kept in index order.
    public static func orderedIndices(_ indices: [Int], lines: [Channel], speed: (URL) -> ChannelProbe.Speed?) -> [Int] {
        indices.sorted { lhs, rhs in
            let left = rank(lines.indices.contains(lhs) ? speed(lines[lhs].url) : nil)
            let right = rank(lines.indices.contains(rhs) ? speed(lines[rhs].url) : nil)
            return left == right ? lhs < rhs : left < right
        }
    }
}
